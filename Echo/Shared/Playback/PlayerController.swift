import AVFoundation
import Foundation
import MediaPlayer
import EchoKit
import Observation
import os
#if os(iOS) || os(tvOS)
import UIKit
#endif

/// The queue and the audio: resolves each track's torrent, streams its file
/// through PopcornTorrent and plays it with AVPlayer. Main thread only.

private let log = Logger(subsystem: "com.monochrome", category: "player")

@MainActor
@Observable
final class PlayerController {
    /// The app's one player (CarPlay and App Intents reach it here).
    static let shared = PlayerController()
    enum Phase: Equatable {
        case idle
        case findingSources
        case connecting(peers: Int)
        case buffering(Double)
        case playing
        case paused
        case failed(String)

        var label: String {
            switch self {
            case .idle: return ""
            case .findingSources: return "Recherche de sources…"
            case .connecting(let peers): return peers > 0 ? "Connexion (\(peers) pairs)…" : "Connexion aux pairs…"
            case .buffering(let p): return "Mise en mémoire \(Int(p * 100)) %"
            case .playing: return "Lecture"
            case .paused: return "En pause"
            case .failed(let message): return message
            }
        }

        var isLoading: Bool {
            switch self {
            case .findingSources, .connecting, .buffering: return true
            default: return false
            }
        }
    }

    private(set) var queue: [Track] = []
    private(set) var index: Int?
    private(set) var phase: Phase = .idle
    private(set) var elapsed: TimeInterval = 0 {
        didSet { elapsedStamp = Date() }
    }
    /// When `elapsed` was last set (every half second while playing).
    @ObservationIgnored private var elapsedStamp = Date()

    /// The position at `date`, between two updates of `elapsed` (synced lyrics).
    func position(at date: Date) -> TimeInterval {
        guard phase == .playing else { return elapsed }
        let p = elapsed + min(max(0, date.timeIntervalSince(elapsedStamp)), 1)
        return duration > 0 ? min(p, duration) : p
    }
    private(set) var duration: TimeInterval = 0
    /// The torrent the current track streams from.
    private(set) var sourceName: String? {
        didSet { isTorrent = false }
    }
    /// The current source is a torrent (seeds and peers mean something); false
    /// for downloads and direct HTTP sources.
    private(set) var isTorrent = false
    /// The YouTube video the track plays from (fallback): its title and codec.
    private(set) var youtubeDetail: (title: String, codec: String)?
    /// The YouTube track streams its HLS (its file could not be built in
    /// time): no equalizer, no ReplayGain, no AutoMix from it.
    private(set) var youtubeStreamed = false
    private(set) var streamStatus = TorrentStreamSession.Status()
    /// Tracks no torrent could provide in this session.
    private(set) var unavailable: Set<String> = []

    /// AutoMix: beatmatched transitions between downloaded or cached tracks
    /// (`AutoMixPlanner`); the crossfade setting covers the others.
    var automix: Bool = UserDefaults.standard.bool(forKey: "playback.automix") {
        didSet { UserDefaults.standard.set(automix, forKey: "playback.automix") }
    }
    /// Seconds of crossfade between tracks; 0: gapless (`TransitionPolicy`).
    var crossfade: TimeInterval = UserDefaults.standard.double(forKey: "playback.crossfade") {
        didSet { UserDefaults.standard.set(crossfade, forKey: "playback.crossfade") }
    }

    /// Repeat off, the whole queue, or the current track (`QueueOrder`).
    var repeatMode: RepeatMode = RepeatMode(rawValue: UserDefaults.standard.string(forKey: "playback.repeat") ?? "") ?? .off {
        didSet {
            UserDefaults.standard.set(repeatMode.rawValue, forKey: "playback.repeat")
            if repeatMode != oldValue { refreshUpcoming() }
            updateRemoteModes()
            extendIfNeeded()
        }
    }
    /// Similar tracks follow when the queue runs out (`Autoplay`).
    var autoplay: Bool = UserDefaults.standard.object(forKey: "playback.autoplay") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(autoplay, forKey: "playback.autoplay")
            extendIfNeeded()
        }
    }
    /// The artist a radio was started from; nil for an album or a list.
    private(set) var radioName: String?
    /// Tracks autoplay appended (by id): "add to queue" goes before them, and
    /// the queue shows them apart.
    private(set) var autoplayIds: Set<String> = []
    /// A radio is being put together (`startRadio`).
    private(set) var isStartingRadio = false
    /// The queue is in shuffled order; `originalQueue` keeps the order to go back to.
    private(set) var isShuffled = false
    /// Sleep timer: playback pauses at this time…
    private(set) var sleepDeadline: Date?
    /// …or at the end of the current track.
    private(set) var sleepAtTrackEnd = false
    static let sleepChoices = [5, 10, 15, 30, 45, 60, 90]

    var current: Track? { index.flatMap { queue.indices.contains($0) ? queue[$0] : nil } }
    var isPlaying: Bool { phase == .playing }
    var hasNext: Bool {
        index.flatMap { QueueOrder.skip(after: $0, count: queue.count, repeat: repeatMode) } != nil || willExtend
    }
    /// The queue grows by itself at its end (autoplay or a radio).
    private var willExtend: Bool { (autoplay || radioName != nil) && repeatMode == .off && index != nil }
    var sleepTimerActive: Bool { sleepDeadline != nil || sleepAtTrackEnd }

    /// The player of the current track. A crossfade starts the next track on a
    /// second player, which then becomes this one.
    @ObservationIgnored private var player = AVQueuePlayer()
    /// The previous track's player while it fades out.
    @ObservationIgnored private var fadingOut: AVQueuePlayer?
    @ObservationIgnored private var fadeTimer: Timer?
    /// AutoMix's bass cut on the current item and on the one fading out.
    @ObservationIgnored private var bass = BassControl()
    @ObservationIgnored private var fadingBass: BassControl?
    /// The plan for "current id>next id", computed from both files; nil plan: none possible.
    @ObservationIgnored private var autoMix: (key: String, plan: AutoMixPlan?)?
    @ObservationIgnored private var autoMixTask: Task<Void, Never>?
    /// The next track, prerolled and set to start on the outgoing one's downbeat.
    @ObservationIgnored private var pendingMix: (player: AVQueuePlayer, work: DispatchWorkItem)?
    /// The next track, as prepared (`prefetchNext`): gapless or crossfaded in
    /// from its file once it is complete on disk.
    @ObservationIgnored private var upcoming: Upcoming? {
        didSet { syncYouTubeFilesInUse() }
    }
    /// The next track's item, queued after the current one (gapless).
    @ObservationIgnored private var queuedItem: AVPlayerItem?
    @ObservationIgnored private let session = TorrentStreamSession()
    @ObservationIgnored private let resolver: SourceResolver
    @ObservationIgnored private let catalog: any MusicCatalog
    /// Fetching tracks to append (`extendIfNeeded`).
    @ObservationIgnored private var extendTask: Task<Void, Never>?
    @ObservationIgnored private var radioTask: Task<Void, Never>?
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var prepareTask: Task<Void, Never>?
    @ObservationIgnored private var lookaheadTask: Task<Void, Never>?
    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var endObserver: NSObjectProtocol?
    @ObservationIgnored private var statusObservation: NSKeyValueObservation?
    /// The torrent picked per release, so the rest of the album stays on it.
    @ObservationIgnored private var chosenTorrent: [String: TorrentCandidate] = [:]
    /// The current track's release and torrent, to prepare the next track again
    /// when repeat or shuffle changes which one it is.
    @ObservationIgnored private var currentSource: (release: Release, torrent: TorrentCandidate)?
    @ObservationIgnored private var originalQueue: [Track] = []
    /// The next track to load starts paused (sleep timer at the end of a track).
    @ObservationIgnored private var startPaused = false
    /// The track's range in the file played: a CUE track of a disc image plays
    /// from `clipStart` to `clipEnd` (nil: the end of the file).
    @ObservationIgnored private var clipStart: TimeInterval = 0
    @ObservationIgnored private var clipEnd: TimeInterval?
    /// Stall recovery (`StallPolicy`): the item playing, reopened at the same
    /// position when AVPlayer gave up on it or stays stuck.
    @ObservationIgnored private var stall = StallPolicy()
    /// A lighter source when the stream does not keep up.
    @ObservationIgnored private var fallback = QualityFallback()
    /// Releases switched to a lighter source: the most bytes per second their
    /// torrents may have.
    @ObservationIgnored private var bitrateCap: [String: Double] = [:]
    /// Where the track restarts once its lighter source plays.
    @ObservationIgnored private var resumeAt: (trackId: String, offset: TimeInterval)?
    /// YouTube, looked up alongside the track's torrents: it plays when nothing
    /// else does, or when the torrents do not come.
    @ObservationIgnored private var youtubeLookup: YouTubeLookup?
    /// When to give up on torrents still loading while YouTube has the track.
    @ObservationIgnored private var arbitration = SourceArbitration()
    /// The track's torrents are still being tried: past them (direct sources,
    /// YouTube, playback), the arbitration has nothing to decide.
    @ObservationIgnored private var arbitrating = false
    /// The YouTube stream playing as HLS (the fallback when its file cannot be
    /// built): its headers go with every item opened on it, and its URLs expire.
    /// nil when YouTube plays from its local file, like any file.
    @ObservationIgnored private var youtubeHLS: YouTubeStream?
    /// The loading track's YouTube file being built (`YouTubeAudioFiles`).
    @ObservationIgnored private var youtubeFileBuild: YouTubeFileBuild?
    /// When the track started loading (system uptime): its YouTube file is
    /// built ahead once it has loaded `YouTubeFilePolicy.prepareAfter`.
    @ObservationIgnored private var loadStartedAt: TimeInterval = 0
    /// A torrent of the loading track was raced: its search found one.
    @ObservationIgnored private var torrentRaced = false
    /// The YouTube files told to `YouTubeAudioFiles` as in use, and the last update sent.
    @ObservationIgnored private var youtubeFilesInUse: Set<String> = []
    @ObservationIgnored private var youtubeInUseUpdate: Task<Void, Never>?
    /// Videos whose file could not be built, and when: streamed as HLS straight
    /// away if they play again soon, built again later (`YouTubeFilePolicy.mayRetryFile`).
    @ObservationIgnored private var youtubeFileFailed: [String: Date] = [:]
    /// Fresh YouTube URLs on the way: the stall watch waits for them. Cancelled
    /// with the track (a reload, a skip, the next track adopted).
    @ObservationIgnored private var youtubeRefresh: Task<Void, Never>?
    @ObservationIgnored private var stallTimer: Timer?
    @ObservationIgnored private var playing: (url: URL, track: Track)? {
        didSet { syncYouTubeFilesInUse() }
    }
    @ObservationIgnored private var itemFailed = false
    @ObservationIgnored private var itemFailure: String?
    /// Paused by an audio interruption (a call): resumed when it ends, if the system says so.
    @ObservationIgnored private var pausedByInterruption = false
    #if os(iOS) || os(tvOS)
    /// Held while a track loads: in the background, between two tracks no audio
    /// plays and the system would suspend the app before the torrent is ready.
    @ObservationIgnored private var loadingTask: UIBackgroundTaskIdentifier = .invalid
    #endif

    static let offlineSourceName = "Sur l'appareil"
    static let bandcampSourceName = "Bandcamp · MP3 128 kbit/s"
    /// The track playing comes from a download.
    var isOffline: Bool { sourceName == Self.offlineSourceName }
    /// The track playing comes from YouTube (fallback).
    var isYouTube: Bool { sourceName == YouTubeSource.sourceName }

    /// A track's YouTube lookup, for the track at `index` (its stream once found).
    private struct YouTubeLookup {
        let trackId: String
        let index: Int
        let task: Task<YouTubeStream?, Never>
        var found: YouTubeStream?
    }

    /// A YouTube file being built for the track at `index`.
    private struct YouTubeFileBuild {
        let trackId: String
        let index: Int
        let task: Task<URL?, Never>
    }

    struct Upcoming {
        let index: Int
        let track: Track
        /// From a torrent: its release, torrent and file.
        var torrent: (release: Release, candidate: TorrentCandidate, matcher: TrackFileMatcher, listed: Track)?
        /// Downloaded: its file (never a range of an image, which loads as usual).
        var offlineURL: URL?
        /// From YouTube (no torrent): its built file and video. `stream`: found by
        /// a fresh search without a torrent, remembered once it plays
        /// (`YouTubeOnlyStore`); nil when it already was.
        var youtube: (file: URL, videoId: String, title: String, codec: String, stream: YouTubeStream?)?

        /// The file it starts from, when it is on disk.
        var localFile: URL? { offlineURL ?? youtube?.file }
    }

    init(resolver: SourceResolver = .shared, catalog: any MusicCatalog = Catalog.shared) {
        self.resolver = resolver
        self.catalog = catalog
        attach(player)
        UserDefaults.standard.removeObject(forKey: "playback.rate")
        configureAudioSession()
        observeAudioSession()
        configureRemoteCommands()
        stallTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.watchStall() }
        }
    }

    // MARK: Queue

    func play(_ tracks: [Track], startAt start: Int = 0) {
        guard tracks.indices.contains(start) else { return }
        radioTask?.cancel()
        isStartingRadio = false
        extendTask?.cancel()
        extendTask = nil
        radioName = nil
        autoplayIds = []
        if isShuffled {
            originalQueue = tracks
            var generator = SystemRandomNumberGenerator()
            queue = QueueOrder.shuffled(tracks, keeping: start, using: &generator).items
            load(0)
        } else {
            queue = tracks
            load(start)
        }
    }

    /// Plays `tracks` in the order given (a mix's energy curve): shuffle,
    /// when on, is turned off first instead of scrambling them.
    func playInOrder(_ tracks: [Track], startAt start: Int = 0) {
        guard tracks.indices.contains(start) else { return }
        if isShuffled {
            isShuffled = false
            originalQueue = []
            updateRemoteModes()
        }
        play(tracks, startAt: start)
    }

    /// Plays `tracks` in shuffled order, and leaves shuffle on.
    func playShuffled(_ tracks: [Track]) {
        guard !tracks.isEmpty else { return }
        isShuffled = true
        updateRemoteModes()
        play(tracks, startAt: Int.random(in: tracks.indices))
    }

    /// Shuffles the queue around the current track, or puts back its order.
    func toggleShuffle() {
        if isShuffled {
            let restored = QueueOrder.unshuffled(queue, original: originalQueue, current: index) { $0.id }
            queue = restored.items
            index = restored.current
            originalQueue = []
        } else {
            originalQueue = queue
            var generator = SystemRandomNumberGenerator()
            let shuffled = QueueOrder.shuffled(queue, keeping: index, using: &generator)
            queue = shuffled.items
            if index != nil { index = shuffled.current }
        }
        isShuffled.toggle()
        refreshUpcoming()
        updateRemoteModes()
    }

    func cycleRepeat() { repeatMode = repeatMode.next }

    /// Pauses after `minutes`; nil turns the sleep timer off.
    func setSleepTimer(minutes: Int?) {
        sleepAtTrackEnd = false
        sleepDeadline = minutes.map { Date().addingTimeInterval(TimeInterval($0) * 60) }
        refreshUpcoming()
    }

    /// Pauses when the current track ends.
    func sleepAfterCurrentTrack() {
        sleepDeadline = nil
        sleepAtTrackEnd = true
        refreshUpcoming()
    }

    func togglePlayPause() {
        finishFade()
        switch phase {
        case .playing: player.pause(); phase = .paused
        case .paused:
            phase = .playing
            // YouTube's HLS paused past its URLs' expiry: fresh ones first (a file does not expire).
            if isYouTube, let i = index, let stream = youtubeHLS, stream.expires <= Date() { reopenYouTube(at: i) } else { player.play() }
        default: break
        }
        updateNowPlaying()
    }

    func next() {
        guard let i = index else { return }
        // Left within its first 30 s while it played: a sign of taste. Not
        // while it was still loading (the listener may just be impatient).
        if let track = current, phase == .playing || phase == .paused, elapsed >= 1, elapsed < 30, duration > 60 {
            TasteStore.shared.recordSkip(track)
        }
        if let n = QueueOrder.skip(after: i, count: queue.count, repeat: repeatMode) { load(n) } else { continueAfterEnd(of: i) }
    }

    /// The track ended by itself: the next one by the repeat mode, the same one
    /// again for repeat one, or a pause for the sleep timer.
    private func advance() {
        guard let i = index else { return }
        if sleepAtTrackEnd {
            sleepAtTrackEnd = false
            startPaused = true
        }
        guard let n = QueueOrder.next(after: i, count: queue.count, repeat: repeatMode) else { continueAfterEnd(of: i); return }
        if n == i, playing != nil {
            if startPaused { startPaused = false; player.pause(); phase = .paused }
            elapsed = 0
            openItem(at: 0)
            updateNowPlaying()
        } else {
            load(n)
        }
    }

    // MARK: Radio and autoplay

    /// Plays a radio of `artist`: their tracks and similar artists', growing as
    /// it plays. `first` (a track the radio was started from) plays first.
    func startRadio(artist: ArtistRef, first: Track? = nil) {
        radioTask?.cancel()
        isStartingRadio = true
        let catalog = self.catalog
        radioTask = Task { [weak self] in
            let tracks = (try? await catalog.radio(artistId: artist.id)) ?? []
            guard let self, !Task.isCancelled else { return }
            self.isStartingRadio = false
            let lead = first.map { [$0] } ?? []
            let picked = Autoplay.pick(tracks, excluding: lead)
            guard !(lead + picked).isEmpty else { return }
            // A radio is in no particular order and never loops.
            if self.repeatMode != .off { self.repeatMode = .off }
            if self.isShuffled {
                self.isShuffled = false
                self.originalQueue = []
                self.updateRemoteModes()
            }
            if let first, let i = self.index, self.current?.id == first.id {
                // Started from the track playing: it plays on, the radio follows it.
                self.extendTask?.cancel()
                self.extendTask = nil
                self.queue = [self.queue[i]] + picked
                self.index = 0
                self.autoplayIds = []
                self.refreshUpcoming()
            } else {
                self.play(lead + picked)
            }
            self.radioName = artist.name
        }
    }

    /// The radio of a track's artist, starting with that track.
    func startRadio(from track: Track) {
        guard let artist = track.artists.first else { return }
        startRadio(artist: artist, first: track)
    }

    /// Appends similar tracks when the queue is about to run out.
    @discardableResult
    private func extendIfNeeded() -> Task<Void, Never>? {
        if let extendTask { return extendTask }
        guard autoplay || radioName != nil, let i = index,
              Autoplay.shouldExtend(index: i, count: queue.count, repeat: repeatMode) else { return nil }
        let seeds = Autoplay.seeds(from: queue, upTo: i)
        guard !seeds.isEmpty else { return nil }
        let catalog = self.catalog
        let task = Task { [weak self] in
            let radios = await withTaskGroup(of: (Int, [Track]).self) { group in
                for (n, seed) in seeds.enumerated() {
                    group.addTask { (n, (try? await catalog.radio(artistId: seed)) ?? []) }
                }
                var out: [(Int, [Track])] = []
                for await r in group { out.append(r) }
                return out.sorted { $0.0 < $1.0 }.map(\.1)
            }
            guard let self, !Task.isCancelled else { return }
            self.extendTask = nil
            self.append(Autoplay.pick(Autoplay.merge(radios), excluding: self.queue))
        }
        extendTask = task
        return task
    }

    private func append(_ tracks: [Track]) {
        guard !tracks.isEmpty, let i = index else { return }
        let hadNext = QueueOrder.next(after: i, count: queue.count, repeat: repeatMode) != nil
        queue += tracks
        autoplayIds.formUnion(tracks.map(\.id))
        if isShuffled { originalQueue += tracks }
        // The current track had nothing to prepare: it has now.
        if !hadNext { refreshUpcoming() }
    }

    /// The queue ran out after `i`: the tracks autoplay is fetching, else stop.
    private func continueAfterEnd(of i: Int) {
        guard willExtend, let task = extendIfNeeded() else { stop(); return }
        phase = .findingSources
        Task { [weak self] in
            await task.value
            guard let self, self.index == i else { return }
            if self.queue.indices.contains(i + 1) { self.load(i + 1) } else { self.stop() }
        }
    }

    func previous() {
        guard let i = index else { return }
        if elapsed > 3 { seek(to: 0) }
        else if i > 0 { load(i - 1) }
        else if repeatMode == .all, queue.count > 1 { load(queue.count - 1) }
        else { seek(to: 0) }
    }

    func playAt(_ i: Int) {
        guard queue.indices.contains(i) else { return }
        load(i)
    }

    // MARK: Editing the queue

    /// Plays `tracks` right after the current one, or now when nothing plays.
    func playNext(_ tracks: [Track]) {
        guard !tracks.isEmpty else { return }
        guard current != nil else { play(tracks); return }
        insert(tracks, at: QueueEdit.nextSlot(current: index))
    }

    /// Queues `tracks` after those to come (before what autoplay added), or
    /// plays them when nothing plays.
    func addToQueue(_ tracks: [Track]) {
        guard !tracks.isEmpty else { return }
        guard current != nil else { play(tracks); return }
        insert(tracks, at: QueueEdit.laterSlot(in: queue, current: index) { autoplayIds.contains($0.id) })
    }

    /// Reorders the tracks to come (List's onMove offsets in `queue`).
    func moveInQueue(from source: IndexSet, to destination: Int) {
        guard let moved = QueueEdit.move(queue, from: source, to: destination, current: index) else { return }
        editQueue { queue = moved }
    }

    /// Removes tracks to come; the current one and those before stay.
    func removeFromQueue(at offsets: IndexSet) {
        editQueue {
            queue = QueueEdit.remove(queue, at: offsets, current: index)
            if isShuffled { originalQueue = QueueEdit.trimmed(originalQueue, toMatch: queue) { $0.id } }
        }
    }

    /// Removes every track to come; the current one plays on.
    func clearUpcoming() {
        guard let i = index, i + 1 < queue.count else { return }
        removeFromQueue(at: IndexSet(integersIn: (i + 1)..<queue.count))
    }

    private func insert(_ tracks: [Track], at slot: Int) {
        editQueue {
            if isShuffled {
                let o = QueueEdit.originalSlot(for: slot, in: queue, original: originalQueue) { $0.id }
                originalQueue.insert(contentsOf: tracks, at: o)
            }
            queue.insert(contentsOf: tracks, at: slot)
            // Queued by the listener: theirs now, even if autoplay had it too.
            autoplayIds.subtract(tracks.map(\.id))
        }
    }

    /// The track that follows when this one ends.
    private var nextTrackId: String? {
        index.flatMap { QueueOrder.next(after: $0, count: queue.count, repeat: repeatMode) }.map { queue[$0].id }
    }

    /// Applies a change to the queue; the next track is prepared again when
    /// it is no longer the same (the one queued for a gapless start goes).
    private func editQueue(_ change: () -> Void) {
        let next = nextTrackId
        change()
        if nextTrackId != next { refreshUpcoming() }
        extendIfNeeded()
    }

    func seek(to seconds: TimeInterval) {
        player.seek(to: CMTime(seconds: clipStart + seconds, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        elapsed = seconds
        updateNowPlaying()
    }

    func stop() {
        loadTask?.cancel()
        prepareTask?.cancel()
        lookaheadTask?.cancel()
        cancelYouTubeLookup()
        cancelYouTubeRefresh()
        cancelYouTubeFileBuild()
        arbitrating = false
        clearTransition()
        player.removeAllItems()
        session.cancel(deleteData: false)
        phase = .idle
        index = nil
        elapsed = 0
        duration = 0
        sourceName = nil
        setYouTube(nil)
        playing = nil
        updateNowPlaying()
        endLoadingTask()
    }

    // MARK: Loading

    private func load(_ i: Int) {
        loadTask?.cancel()
        lookaheadTask?.cancel()
        clearTransition()
        player.removeAllItems()
        index = i
        elapsed = 0
        clipStart = 0
        clipEnd = nil
        playing = nil
        stall.reset()
        fallback.reset()
        cancelYouTubeLookup()
        cancelYouTubeFileBuild()
        loadStartedAt = ProcessInfo.processInfo.systemUptime
        arbitration.reset(now: loadStartedAt)
        arbitrating = true
        torrentRaced = false
        cancelYouTubeRefresh()
        duration = queue[i].duration
        sourceName = nil
        setYouTube(nil)
        currentSource = nil
        streamStatus = .init()
        phase = .findingSources
        pausedByInterruption = false
        beginLoadingTask()
        updateNowPlaying()
        let track = queue[i]
        loadTask = Task { [weak self] in await self?.stream(track, at: i) }
        extendIfNeeded()
    }

    private func stream(_ track: Track, at i: Int) async {
        // A hearthis.at set: its MP3, no catalog and no torrent.
        if let path = DJSet.path(of: track) {
            session.cancel(deleteData: false)
            guard let url = await HearthisSource.shared.stream(path: path) else {
                guard !Task.isCancelled, index == i else { return }
                unavailable.insert(track.id)
                phase = .failed("Ce set n'est plus disponible sur hearthis.at.")
                if !hasNext { endLoadingTask() }
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                if !Task.isCancelled, index == i, hasNext { next() }
                return
            }
            guard !Task.isCancelled, index == i else { return }
            sourceName = HearthisSource.sourceName
            startPlayback(url, track: track)
            prefetchNext(after: i, release: nil)
            return
        }
        // An Audiomack song from a search: its MP3, no catalog and no torrent.
        if let id = AudiomackSong.id(of: track) {
            session.cancel(deleteData: false)
            phase = .buffering(0)
            guard let url = await AudiomackSource.shared.localFile(id: id) else {
                guard !Task.isCancelled, index == i else { return }
                unavailable.insert(track.id)
                phase = .failed("Ce titre n'est pas lisible sur Audiomack (clé API absente ou titre retiré).")
                if !hasNext { endLoadingTask() }
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                if !Task.isCancelled, index == i, hasNext { next() }
                return
            }
            guard !Task.isCancelled, index == i else { return }
            sourceName = AudiomackSource.sourceName
            currentSource = nil
            streamStatus = .init()
            startPlayback(url, track: track)
            prefetchNext(after: i, release: nil)
            return
        }
        if track.artworkURL == nil { Task { await self.fillArtwork(of: track, at: i) } }
        // Downloaded: from the device, no torrent.
        if let offline = DownloadManager.shared.localTrack(id: track.id) {
            sourceName = Self.offlineSourceName
            startPlayback(offline.url, track: track, range: offline.range)
            prefetchNext(after: i, release: nil)
            return
        }
        // No torrent nor direct source last time, and its YouTube file still cached: from it,
        // without the search (done again once that answer is a week old).
        if youtubeMayPlay(track), let known = YouTubeOnlyStore.shared.entry(for: track.id),
           let file = YouTubeAudioFiles.shared.cachedFile(videoId: known.videoId) {
            log.info("YouTube file \(known.videoId, privacy: .public) for \(track.title, privacy: .public): no torrent last time")
            playYouTubeFile(file, title: known.title, codec: known.codec, track: track, at: i)
            return
        }
        // YouTube is looked up alongside the torrents: it stands in when they fail or do not come.
        lookUpYouTube(track, at: i)
        // Played before from a torrent still in the stream cache: straight from it,
        // without the catalog and the providers (its other torrents if it fails).
        if let known = PlayedSourcesStore.shared.entry(for: track.id), StreamCache.isCached(known.candidate.infoHash),
           !tooHeavy(known.candidate, of: known.release) {
            chosenTorrent[known.release.id] = known.candidate
            learnGenre(of: known.release)
            do {
                try await play(track, at: i, from: known.release, listed: known.listed)
                return
            } catch is CancellationError {
                return
            } catch {
                // Searched afresh below.
            }
        }
        // The release whose torrents were searched: whether that search found none for sure.
        var searched: Release?
        do {
            let (release, listed) = try await resolver.playableRelease(for: track)
            searched = release
            try Task.checkCancellation()
            learnGenre(of: release)
            var lastError: Error
            do {
                try await play(track, at: i, from: release, listed: listed)
                return
            } catch is CancellationError {
                return
            } catch {
                lastError = error
            }
            // None of its torrents plays the song (a pack without it, dead ones): the other
            // releases holding it (a single's album, a soundtrack).
            for alt in await resolver.alternatives(for: track, excluding: Set([release.id] + [track.releaseId].compactMap { $0 })).prefix(3) {
                try Task.checkCancellation()
                do {
                    try await play(track, at: i, from: alt.release, listed: alt.track)
                    return
                } catch is CancellationError {
                    return
                } catch {
                    lastError = error
                }
            }
            throw lastError
        } catch is CancellationError {
            return
        } catch {
            guard index == i else { return }
            arbitrating = false
            var conclusive = false
            if let searched { conclusive = await resolver.foundNothing(for: searched.id) }
            let noTorrent = YouTubeFilePolicy.foundNoTorrent(raced: torrentRaced, error: error, conclusive: conclusive)
            // No torrent plays it: a direct source (Bandcamp, Audiomack, hearthis), if one streams it,
            // else YouTube. In that order, even when YouTube answered first. YouTube's file is
            // built meanwhile, ready if it comes to that.
            prepareYouTubeFile(for: track, at: i)
            if await playFromDirectSource(track, at: i) { return }
            if await playFromYouTube(track, at: i, remember: noTorrent) { return }
            guard index == i, !Task.isCancelled else { return }
            unavailable.insert(track.id)
            phase = .failed(error.localizedDescription)
            if !hasNext { endLoadingTask() }
            // Skip to the next track after a moment, like a dead link in a playlist.
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            if !Task.isCancelled, index == i, hasNext { next() }
        }
    }

    /// Plays `track` from one of `release`'s torrents (`listed`: the track as the release
    /// lists it); throws when none of them plays it.
    private func play(_ track: Track, at i: Int, from release: Release, listed: Track) async throws {
        let wanted = TrackFileMatcher.Wanted(listed, release: release.title)
        let matcher = TrackFileMatcher(wanted: wanted, discCount: release.discCount ?? 1)
        var lastError: Error = SourceError.noTorrent(release.title)
        // The release's torrent, on disk or playing: tried alone before the providers are asked.
        var pool: [TorrentCandidate] = []
        if let chosen = chosenTorrent[release.id], StreamCache.isCached(chosen.infoHash) || session.canReuse(chosen.infoHash) {
            pool = [chosen]
        } else {
            pool = try await ranked(release)
        }
        var next = 0
        var searched = pool.count != 1 || chosenTorrent[release.id] == nil
        while next < pool.count || !searched {
            if next >= pool.count {
                // The torrent on disk failed: the others.
                searched = true
                let tried = Set(pool.map(\.infoHash))
                pool += try await ranked(release).filter { !tried.contains($0.infoHash) }
                guard next < pool.count else { break }
            }
            try Task.checkCancellation()
            // The torrent playing or prepared resumes alone; others race, a few at a time:
            // the first one ready plays.
            let batch = session.canReuse(pool[next].infoHash)
                ? [pool[next]] : Array(pool[next..<min(next + Self.raceWidth, pool.count)])
            next += batch.count
            phase = .connecting(peers: 0)
            sourceName = batch[0].name
            isTorrent = true
            torrentRaced = true
            do {
                var links: [(magnet: String, infoHash: String)] = []
                for c in batch { links.append((await StreamCache.startLink(for: c), c.infoHash)) }
                try Task.checkCancellation()
                let result = try await session.race(links, matcher: matcher) { [weak self] status in
                    self?.streamStatus = status
                    guard let self, self.phase.isLoading else { return }
                    self.phase = status.hasMetadata ? .buffering(Double(status.bufferingProgress)) : .connecting(peers: status.peers)
                }
                for i in result.missing { await discard(batch[i], of: release) }
                try Task.checkCancellation()
                let candidate = batch[result.winner]
                sourceName = candidate.name
                isTorrent = true
                chosenTorrent[release.id] = candidate
                currentSource = (release, candidate)
                PlayedSourcesStore.shared.record(trackId: track.id, release: release, listed: listed, candidate: candidate)
                YouTubeOnlyStore.shared.forget(trackId: track.id)
                let range = await clipRange(for: track, matcher: matcher, release: release)
                try Task.checkCancellation()
                // A file already complete on disk (the cache, a prefetch) plays from it:
                // AVPlayer sees its end, which a stream from the local server does not
                // always post (watchEnd), so the next track follows without a gap.
                let local = range == nil ? session.localFileURL(for: matcher, infoHash: candidate.infoHash) : nil
                startPlayback(local ?? result.url, track: track, range: range)
                prefetchNext(after: i, release: release)
                return
            } catch is CancellationError {
                throw CancellationError()
            } catch let race as TorrentStreamSession.RaceError {
                for failure in race.failures {
                    if case TorrentStreamSession.StreamError.notInTorrent = failure.error {
                        await discard(batch[failure.index], of: release)
                    }
                }
                lastError = race.failures.last?.error ?? lastError
            } catch {
                lastError = error
            }
        }
        throw lastError
    }

    /// The release's torrents, best first (the one picked earlier first), at most 6.
    private func ranked(_ release: Release) async throws -> [TorrentCandidate] {
        var candidates = await resolver.candidates(for: release).map(\.candidate)
        candidates.removeAll { tooHeavy($0, of: release) }
        if let chosen = chosenTorrent[release.id], !tooHeavy(chosen, of: release) {
            candidates.removeAll { $0.infoHash == chosen.infoHash }
            candidates.insert(chosen, at: 0)
        }
        try Task.checkCancellation()
        guard !candidates.isEmpty else { throw SourceError.noTorrent(release.title) }
        return Array(candidates.prefix(6))
    }

    /// The release's genre comes with it: kept for the taste profile and the
    /// mixes, without asking the catalog again.
    private func learnGenre(of release: Release) {
        guard let genre = release.genreId, !release.id.contains(":"),
              TasteStore.shared.settings.releaseGenres[release.id]?.isEmpty ?? true else { return }
        TasteStore.shared.learn(releaseGenres: [release.id: genre])
    }

    /// A track kept without a cover (saved before the catalog gave one): its
    /// release's, in the queue and in the library.
    private func fillArtwork(of track: Track, at i: Int) async {
        guard let url = (try? await resolver.release(for: track))?.artworkURL else { return }
        if queue.indices.contains(i), queue[i].id == track.id, queue[i].artworkURL == nil {
            queue[i] = queue[i].withArtwork(url)
            updateNowPlaying()
        }
        LibraryStore.shared.update { $0.fillArtwork(url, forTrack: track.id) }
    }

    /// Plays `track` from Bandcamp (direct HTTP, MP3 128); false when Bandcamp has
    /// no stream of it.
    private func playFromDirectSource(_ track: Track, at i: Int) async -> Bool {
        guard let release = try? await resolver.release(for: track), !Task.isCancelled, index == i else { return false }
        let listed = release.tracks.first { $0.id == track.id } ?? track
        guard let hit = await DirectSources.stream(for: listed, in: release), !Task.isCancelled, index == i else { return false }
        var url = hit.url
        if let id = AudiomackSource.id(ofPlaceholder: url) {
            guard let file = await AudiomackSource.shared.localFile(id: id), !Task.isCancelled, index == i else { return false }
            url = file
        }
        session.cancel(deleteData: false)
        sourceName = hit.source
        currentSource = nil
        streamStatus = .init()
        YouTubeOnlyStore.shared.forget(trackId: track.id)
        startPlayback(url, track: track)
        prefetchNext(after: i, release: nil)
        return true
    }

    // MARK: YouTube fallback

    /// A catalog track YouTube may stand in for (setting on; not a DJ set nor an Audiomack song).
    private func youtubeMayPlay(_ track: Track) -> Bool {
        SourceSettings.shared.youtubeFallback && DJSet.path(of: track) == nil && AudiomackSong.id(of: track) == nil
    }

    /// Starts looking `track` up on YouTube, unless it already is for that slot.
    private func lookUpYouTube(_ track: Track, at i: Int) {
        guard youtubeMayPlay(track) else { return }
        if let lookup = youtubeLookup, lookup.trackId == track.id, lookup.index == i { return }
        youtubeLookup?.task.cancel()
        let task = Task { [weak self] () -> YouTubeStream? in
            let found = await YouTubeSource.shared.stream(for: track)
            // Kept for the arbitration, which cannot wait on the task.
            if let found, !Task.isCancelled, let self, self.youtubeLookup?.trackId == track.id, self.youtubeLookup?.index == i {
                self.youtubeLookup?.found = found
            }
            return found
        }
        youtubeLookup = YouTubeLookup(trackId: track.id, index: i, task: task)
    }

    private func cancelYouTubeLookup() {
        youtubeLookup?.task.cancel()
        youtubeLookup = nil
    }

    private func cancelYouTubeRefresh() {
        youtubeRefresh?.cancel()
        youtubeRefresh = nil
    }

    /// The track's YouTube stream, asked now: joins the lookup started with its torrents
    /// if it still runs, else the source's cache (fresh URLs once they near expiry; a
    /// failed lookup tried again).
    private func lookedUpYouTube(_ track: Track) async -> YouTubeStream? {
        guard youtubeMayPlay(track) else { return nil }
        return await YouTubeSource.shared.stream(for: track)
    }

    /// Plays `track` from YouTube once its lookup ends; false when YouTube has no stream of it.
    /// `remember`: its search found no torrent at all (`YouTubeOnlyStore`).
    private func playFromYouTube(_ track: Track, at i: Int, remember: Bool = false) async -> Bool {
        guard !Task.isCancelled, index == i, let stream = await lookedUpYouTube(track),
              !Task.isCancelled, index == i else { return false }
        await playFromYouTube(stream, track: track, at: i, remember: remember)
        return true
    }

    /// Plays `track` from YouTube: from its local file, like a torrent's (equalizer,
    /// ReplayGain, transitions), built now or joined if it is being built, waited for
    /// `YouTubeFilePolicy.fileWait` at most; else from its HLS stream.
    private func playFromYouTube(_ stream: YouTubeStream, track: Track, at i: Int, remember: Bool = false) async {
        guard index == i else { return }
        arbitrating = false
        // The torrents stop: the file downloads alone.
        session.cancel(deleteData: false)
        currentSource = nil
        streamStatus = .init()
        if phase.isLoading { phase = .buffering(0) }
        // Shown as the source while its file is awaited (not the torrent that was loading).
        if sourceName != YouTubeSource.sourceName {
            sourceName = YouTubeSource.sourceName
            setYouTube((stream.title, stream.codecLabel))
        }
        let file = mayBuildFile(of: stream.videoId)
            ? await firstResult(of: buildYouTubeFile(stream, track: track, at: i), within: YouTubeFilePolicy.fileWait) : nil
        guard !Task.isCancelled, index == i else { return }
        if remember { YouTubeOnlyStore.shared.record(trackId: track.id, stream: stream) }
        // An official video of another length (an intro): the failed source's position
        // means nothing in it, the track starts over.
        if let resume = resumeAt, resume.trackId == track.id, stream.kind == .officialVideo, let length = stream.duration,
           abs(length - track.duration) > max(4, 0.03 * track.duration) {
            resumeAt = (track.id, 0)
        }
        log.info("YouTube: \(stream.videoId, privacy: .public) (\(stream.kind.rawValue, privacy: .public)) for \(track.title, privacy: .public)")
        if let file {
            playYouTubeFile(file, title: stream.title, codec: stream.codecLabel, track: track, at: i)
            return
        }
        // Its file could not be built in time: streamed, without equalizer nor
        // normalization. The build goes on, for the next time.
        log.error("YouTube file of \(stream.videoId, privacy: .public) not ready: HLS stream instead")
        stall.reset()
        fallback.reset()
        sourceName = YouTubeSource.sourceName
        setYouTube((stream.title, stream.codecLabel), hls: stream)
        startPlayback(stream.url, track: track)
        prefetchNext(after: i, release: nil)
    }

    /// Plays `track` from its YouTube file, like any local file.
    private func playYouTubeFile(_ file: URL, title: String, codec: String, track: Track, at i: Int) {
        guard index == i else { return }
        arbitrating = false
        // A new source: the reopens spent on the one that failed do not count against it.
        stall.reset()
        fallback.reset()
        session.cancel(deleteData: false)
        sourceName = YouTubeSource.sourceName
        currentSource = nil
        streamStatus = .init()
        setYouTube((title, codec))
        startPlayback(file, track: track)
        prefetchNext(after: i, release: nil)
    }

    /// The YouTube video shown as the source (nil: not YouTube); `hls`: the stream
    /// played as HLS, nil when YouTube plays from its file.
    private func setYouTube(_ detail: (title: String, codec: String)?, hls: YouTubeStream? = nil) {
        youtubeHLS = hls
        youtubeDetail = detail
        youtubeStreamed = hls != nil
    }

    /// Builds the YouTube file of the track at `i` from `stream`, or joins its build.
    /// Ends with nil when it fails (logged). Cancelled when the track is left or
    /// another source plays it; it goes on while its HLS stands in.
    @discardableResult
    private func buildYouTubeFile(_ stream: YouTubeStream, track: Track, at i: Int) -> Task<URL?, Never> {
        if let build = youtubeFileBuild, build.trackId == track.id, build.index == i { return build.task }
        youtubeFileBuild?.task.cancel()
        let task = Task<URL?, Never> { [weak self] in
            do {
                return try await YouTubeAudioFiles.shared.file(for: stream, track: track)
            } catch is CancellationError {
                return nil
            } catch {
                log.error("YouTube file of \(stream.videoId, privacy: .public): \(error.localizedDescription, privacy: .public)")
                self?.youtubeFileFailed[stream.videoId] = Date()
                return nil
            }
        }
        youtubeFileBuild = YouTubeFileBuild(trackId: track.id, index: i, task: task)
        return task
    }

    /// YouTube is likely to play the loading track (no torrent found): its file is
    /// built from now on, once its stream is known.
    private func prepareYouTubeFile(for track: Track, at i: Int) {
        guard youtubeMayPlay(track) else { return }
        if let build = youtubeFileBuild, build.trackId == track.id, build.index == i { return }
        Task { [weak self] in
            guard let self, let stream = await self.lookedUpYouTube(track),
                  self.index == i, self.playing == nil, self.queue.indices.contains(i), self.queue[i].id == track.id else { return }
            self.buildYouTubeFile(stream, track: track, at: i)
        }
    }

    private func cancelYouTubeFileBuild() {
        youtubeFileBuild?.task.cancel()
        youtubeFileBuild = nil
    }

    /// Whether to build the video's file: not again soon after its build failed.
    private func mayBuildFile(of videoId: String) -> Bool {
        YouTubeFilePolicy.mayRetryFile(failedAt: youtubeFileFailed[videoId])
    }

    /// The build's file, or nil once `seconds` have passed (the build goes on) or
    /// when the caller is cancelled.
    private func firstResult(of build: Task<URL?, Never>, within seconds: TimeInterval) async -> URL? {
        let gate = FirstResult<URL?>()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<URL?, Never>) in
                gate.wait(continuation)
                let timer = Task { @MainActor in
                    try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                    gate.resume(nil)
                }
                Task { @MainActor in
                    gate.resume(await build.value)
                    timer.cancel()
                }
            }
        } onCancel: {
            Task { @MainActor in gate.resume(nil) }
        }
    }

    /// The YouTube files playing, fading out or prepared: never pruned nor cleared
    /// (`YouTubeAudioFiles.setInUse`); those being built are kept by the builder.
    private func syncYouTubeFilesInUse() {
        let folder = YouTubeAudioFiles.directory.standardizedFileURL.path
        var urls = [playing?.url, upcoming?.youtube?.file]
        if let fading = fadingOut?.currentItem?.asset as? AVURLAsset { urls.append(fading.url) }
        let ids = Set(urls.compactMap { $0 }.filter { $0.isFileURL && $0.deletingLastPathComponent().standardizedFileURL.path == folder }
            .map { $0.deletingPathExtension().lastPathComponent })
        guard ids != youtubeFilesInUse else { return }
        youtubeFilesInUse = ids
        // In order: each update waits for the one before.
        let previous = youtubeInUseUpdate
        youtubeInUseUpdate = Task {
            await previous?.value
            await YouTubeAudioFiles.shared.setInUse(ids)
        }
    }

    /// Torrents still loading while YouTube has the track ready (`SourceArbitration`):
    /// past their grace, the load goes to YouTube. Loading for a while already, its
    /// file is built ahead (`YouTubeFilePolicy.prepareAfter`), ready by then.
    private func watchArbitration() {
        guard arbitrating, playing == nil, phase.isLoading, let i = index, queue.indices.contains(i),
              let lookup = youtubeLookup, lookup.index == i, lookup.trackId == queue[i].id,
              SourceSettings.shared.youtubeFallback else { return }
        let s = streamStatus
        let now = ProcessInfo.processInfo.systemUptime
        if YouTubeFilePolicy.shouldPrepare(loadingFor: now - loadStartedAt, streamFound: lookup.found != nil), let stream = lookup.found {
            buildYouTubeFile(stream, track: queue[i], at: i)
        }
        let decision = arbitration.tick(now: now, hasMetadata: s.hasMetadata,
                                        downloadSpeed: s.downloadSpeed, bufferingProgress: Double(s.bufferingProgress))
        guard decision == .useYouTube, let stream = lookup.found else { return }
        let track = queue[i]
        log.info("Torrents not coming for \(track.title, privacy: .public): YouTube instead")
        arbitrating = false
        // The torrent race stops with its task.
        loadTask?.cancel()
        loadTask = Task { [weak self] in await self?.playFromYouTube(stream, track: track, at: i) }
    }

    /// The source stopped for good mid-track (`StallPolicy.fail`): the rest of
    /// the track from YouTube, from the same position. False: not for this
    /// track or source (a download, YouTube itself).
    private func resumeFromYouTube(at i: Int, failure: String) -> Bool {
        let track = queue[i]
        guard youtubeMayPlay(track), !isYouTube, !isOffline else { return false }
        let offset = elapsed
        log.info("Source failed at \(Int(offset), privacy: .public) s: YouTube for the rest of \(track.title, privacy: .public)")
        playing = nil
        clearTransition()
        player.removeAllItems()
        phase = .findingSources
        beginLoadingTask()
        resumeAt = (track.id, offset)
        loadTask?.cancel()
        loadTask = Task { [weak self] in
            guard let self else { return }
            if await self.playFromYouTube(track, at: i) { return }
            guard !Task.isCancelled, self.index == i else { return }
            self.resumeAt = nil
            self.giveUp(on: i, message: failure)
        }
        return true
    }

    /// YouTube's HLS stream stalled or failed (a 403 once its URLs expired, the
    /// network): its file if built since, else fresh URLs, then the same position.
    /// The old ones if none come. Not for a YouTube file, reopened like any file.
    private func reopenYouTube(at i: Int) {
        guard let track = playing?.track, let stream = youtubeHLS else { return }
        let offset = elapsed
        itemFailed = false
        if let file = YouTubeAudioFiles.shared.cachedFile(videoId: stream.videoId) {
            log.info("YouTube: file of \(stream.videoId, privacy: .public) ready, playing on from it")
            setYouTube((stream.title, stream.codecLabel))
            playing = (file, track)
            openItem(at: offset)
            return
        }
        youtubeRefresh?.cancel()
        youtubeRefresh = Task { [weak self] in
            let fresh = await YouTubeSource.shared.refreshedStream(for: track)
            // Cancelled (main actor, like this): the track was reloaded or left meanwhile.
            guard let self, !Task.isCancelled else { return }
            self.youtubeRefresh = nil
            guard self.index == i, self.isYouTube, self.youtubeHLS != nil, self.playing?.track.id == track.id else { return }
            if let fresh {
                log.info("YouTube: fresh URLs for \(fresh.videoId, privacy: .public)")
                self.setYouTube((fresh.title, fresh.codecLabel), hls: fresh)
                self.playing = (fresh.url, track)
            }
            self.openItem(at: offset)
        }
    }

    /// Torrents started at once for a track (the first one ready plays).
    nonisolated static let raceWidth = 3

    /// A torrent that does not hold the release's track: not offered again.
    private func discard(_ candidate: TorrentCandidate, of release: Release) async {
        await resolver.discard(candidate.infoHash, for: release.id)
        PlayedSourcesStore.shared.forget(infoHash: candidate.infoHash, releaseId: release.id)
        if chosenTorrent[release.id]?.infoHash == candidate.infoHash { chosenTorrent[release.id] = nil }
    }

    /// Prepares the next track while this one plays: its file prefetched when
    /// it is in the same torrent, else its own torrent started ahead of time
    /// (rate-limited until the current file is complete).
    private func prefetchNext(after i: Int, release: Release?) {
        prepareTask?.cancel()
        defer { lookAhead(after: i) }
        // Repeat one replays the file playing: nothing to prepare. Nor when the
        // sleep timer stops at the end of this track.
        guard !sleepAtTrackEnd, let n = QueueOrder.next(after: i, count: queue.count, repeat: repeatMode), n != i else { return }
        let next = queue[n]
        guard DJSet.path(of: next) == nil, AudiomackSong.id(of: next) == nil else { return }
        if let offline = DownloadManager.shared.localTrack(id: next.id) {
            if offline.range == nil { upcoming = Upcoming(index: n, track: next, offlineURL: offline.url) }
            return
        }
        // No torrent last time: from its YouTube file, gapless or crossfaded in like a download's.
        let youtubeOnly = youtubeMayPlay(next) ? YouTubeOnlyStore.shared.entry(for: next.id) : nil
        if let known = youtubeOnly, let file = YouTubeAudioFiles.shared.cachedFile(videoId: known.videoId) {
            upcoming = Upcoming(index: n, track: next, youtube: (file, known.videoId, known.title, known.codec, nil))
            return
        }
        prepareTask = Task { [weak self] in
            guard let self else { return }
            // Its file no longer cached: built again.
            if youtubeOnly != nil {
                await self.prepareYouTube(next, at: n, after: i, remember: false)
                return
            }
            do {
                let nextRelease: Release, listed: Track
                let known = PlayedSourcesStore.shared.entry(for: next.id).flatMap { StreamCache.isCached($0.candidate.infoHash) ? $0 : nil }
                if let known {
                    (nextRelease, listed) = (known.release, known.listed)
                    if self.chosenTorrent[nextRelease.id] == nil { self.chosenTorrent[nextRelease.id] = known.candidate }
                } else if let release, next.releaseId == release.id {
                    (nextRelease, listed) = (release, release.tracks.first { $0.id == next.id } ?? next)
                } else {
                    (nextRelease, listed) = try await self.resolver.playableRelease(for: next)
                }
                let candidate: TorrentCandidate
                if let chosen = self.chosenTorrent[nextRelease.id] {
                    candidate = chosen
                } else if let best = await self.resolver.candidates(for: nextRelease).first?.candidate {
                    candidate = best
                } else {
                    // No torrent: YouTube's file, unless a direct source plays it (it comes first).
                    // Remembered only when the providers answered "none" (not when they timed out).
                    guard !Task.isCancelled, self.index == i,
                          await DirectSources.stream(for: listed, in: nextRelease) == nil else { return }
                    let none = await self.resolver.foundNothing(for: nextRelease.id)
                    await self.prepareYouTube(next, at: n, after: i, remember: none)
                    return
                }
                guard !Task.isCancelled, self.index == i else { return }
                let wanted = TrackFileMatcher.Wanted(listed, release: nextRelease.title)
                let matcher = TrackFileMatcher(wanted: wanted, discCount: nextRelease.discCount ?? 1)
                self.upcoming = Upcoming(index: n, track: next, torrent: (nextRelease, candidate, matcher, listed))
                let link = await StreamCache.startLink(for: candidate)
                guard !Task.isCancelled, self.index == i else { return }
                self.session.prepare(magnet: link, infoHash: candidate.infoHash, matcher: matcher)
            } catch {
                // Nothing prepared: the track starts from scratch when it comes up.
            }
        }
    }

    /// Prepares the next track's YouTube file (no torrent has it): built while this
    /// one plays, then queued or crossfaded in from it. `remember`: found by a fresh
    /// search, recorded once it plays.
    private func prepareYouTube(_ next: Track, at n: Int, after i: Int, remember: Bool) async {
        guard youtubeMayPlay(next), let stream = await YouTubeSource.shared.stream(for: next),
              !Task.isCancelled, index == i, mayBuildFile(of: stream.videoId) else { return }
        do {
            let file = try await YouTubeAudioFiles.shared.file(for: stream, track: next)
            guard !Task.isCancelled, index == i, queue.indices.contains(n), queue[n].id == next.id else { return }
            log.info("YouTube file of \(stream.videoId, privacy: .public) ready for the next track")
            upcoming = Upcoming(index: n, track: next, youtube: (file, stream.videoId, stream.title, stream.codecLabel, remember ? stream : nil))
        } catch {
            if !(error is CancellationError) {
                log.error("YouTube file of \(stream.videoId, privacy: .public) for the next track: \(error.localizedDescription, privacy: .public)")
                youtubeFileFailed[stream.videoId] = Date()
            }
        }
    }

    /// How many tracks past the current one get their release and torrents
    /// looked up while it plays.
    nonisolated static let lookaheadCount = 3

    /// Looks up the next few tracks' releases and torrents (after the next
    /// track is prepared, one at a time), so that they start sooner, and
    /// greys out those without any source before they come up.
    private func lookAhead(after i: Int) {
        lookaheadTask?.cancel()
        let indices = QueueOrder.upcoming(after: i, count: queue.count, repeat: repeatMode, limit: Self.lookaheadCount)
        let tracks = indices.map { queue[$0] }.filter { DownloadManager.shared.localTrack(id: $0.id) == nil && DJSet.path(of: $0) == nil
                                                    && AudiomackSong.id(of: $0) == nil }
        guard !tracks.isEmpty else { return }
        let prepare = prepareTask
        lookaheadTask = Task { [weak self] in
            await prepare?.value
            for track in tracks {
                guard let self, !Task.isCancelled else { return }
                // Catalog unreachable: nothing known, nothing greyed.
                guard let found = try? await self.resolver.hasSource(for: track), !Task.isCancelled else { continue }
                guard !found else { continue }
                // Without a torrent, a Bandcamp stream still plays it.
                if let release = try? await self.resolver.release(for: track),
                   await DirectSources.stream(for: release.tracks.first { $0.id == track.id } ?? track, in: release) != nil {
                    continue
                }
                // Else YouTube (its search only; the stream is fetched when the track comes up).
                if self.youtubeMayPlay(track), await YouTubeSource.shared.match(for: track) != nil { continue }
                guard !Task.isCancelled else { return }
                self.unavailable.insert(track.id)
            }
        }
    }

    /// The track's range when it is part of a disc image: from its CUE sheet,
    /// else estimated from the catalog's durations of the tracks before it.
    /// nil for a track in its own file.
    private func clipRange(for track: Track, matcher: TrackFileMatcher, release: Release) async -> (start: TimeInterval, end: TimeInterval?)? {
        guard case .image(_, let cueIndex)? = session.location(of: matcher) else { return nil }
        let sheet = await session.cueSheet(at: cueIndex)
        return TrackRange.inImage(wanted: matcher.wanted, sheet: sheet, releaseTracks: release.tracks)
    }

    private func startPlayback(_ url: URL, track: Track, range: (start: TimeInterval, end: TimeInterval?)? = nil) {
        clipStart = range?.start ?? 0
        clipEnd = range?.end
        if let end = clipEnd { duration = end - clipStart }
        playing = (url, track)
        arbitrating = false
        // Another source plays it: YouTube's file is not needed.
        if sourceName != YouTubeSource.sourceName { cancelYouTubeFileBuild() }
        unavailable.remove(track.id)
        // Resumed from another source (lighter, YouTube): the same play, already counted.
        if resumeAt?.trackId != track.id {
            LibraryStore.shared.update { $0.recordPlay(self.current ?? track) }
            ScrobbleCenter.shared.trackStarted(self.current ?? track)
            StatsStore.shared.trackStarted(self.current ?? track)
        }
        phase = startPaused ? .paused : .playing
        startPaused = false
        var offset: TimeInterval = 0
        if let resume = resumeAt, resume.trackId == track.id { offset = resume.offset }
        resumeAt = nil
        openItem(at: offset)
        updateNowPlaying()
        endLoadingTask()
    }

    /// A new item for the track playing, `offset` seconds into it.
    private func openItem(at offset: TimeInterval) {
        guard let url = playing?.url else { return }
        let item = makeItem(url)
        if let end = clipEnd { item.forwardPlaybackEndTime = CMTime(seconds: end, preferredTimescale: 600) }
        observe(item)
        player.replaceCurrentItem(with: item)
        if clipStart + offset > 0 {
            item.seek(to: CMTime(seconds: clipStart + offset, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero, completionHandler: nil)
        }
        if phase != .paused { player.play() }
    }

    /// Status and end of the current track's item.
    private func observe(_ item: AVPlayerItem) {
        itemFailed = false
        itemFailure = nil
        statusObservation = item.observe(\.status) { [weak self] item, _ in
            let failed = item.status == .failed
            let message = item.error?.localizedDescription
            let seconds = item.duration.seconds
            Task { @MainActor in
                guard let self else { return }
                // Reopened by the stall watch (watchStall), up to twice a minute.
                if failed { self.itemFailed = true; self.itemFailure = message }
                else if seconds.isFinite, seconds > 0 {
                    if self.rejectOtherRecording(itemSeconds: seconds) { return }
                    self.duration = (self.clipEnd.map { min($0, seconds) } ?? seconds) - self.clipStart
                    self.updateNowPlaying()
                }
            }
        }
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.itemEnded(advanced: true) }
        }
    }

    /// A torrent's file whose length is far from the catalog's (a live take, an
    /// edit): that torrent is dropped for the release and the track loaded again
    /// from another source.
    private func rejectOtherRecording(itemSeconds: Double) -> Bool {
        guard let source = currentSource, clipEnd == nil, clipStart == 0, let i = index, queue.indices.contains(i),
              SourceResolver.otherRecording(expected: queue[i].duration, actual: itemSeconds)
        else { return false }
        print("Another recording in \(source.torrent.name): \(Int(itemSeconds)) s for \(Int(queue[i].duration)) s")
        currentSource = nil
        Task {
            await discard(source.torrent, of: source.release)
            guard index == i else { return }
            load(i)
        }
        return true
    }

    /// The current track's item has ended. `advanced`: the queue player has
    /// already moved on to the queued item (AVPlayer's end notification).
    private func itemEnded(advanced: Bool) {
        if let queued = queuedItem, let upcoming {
            if !advanced, player.currentItem !== queued { player.advanceToNextItem() }
            if player.currentItem === queued {
                adopt(upcoming, item: queued)
                return
            }
        }
        advance()
    }

    /// AVPlayer does not always post the end of a streamed file: the local
    /// server's last response may stay open, and the clock runs on past the
    /// file's duration in silence. Past it by 0.3 s, the track has ended.
    private func watchEnd() {
        guard phase == .playing, clipEnd == nil, let item = player.currentItem else { return }
        let length = item.duration.seconds
        let now = item.currentTime().seconds
        guard length.isFinite, length > 0, now.isFinite, now >= length + 0.3 else { return }
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = nil
        itemEnded(advanced: false)
    }

    // MARK: Transitions

    /// Queues the next track (gapless) or starts its crossfade, once its file
    /// is complete on disk. Not for CUE tracks (ranges of one image).
    private func watchTransition() {
        guard phase == .playing, playing != nil, clipStart == 0, clipEnd == nil, fadingOut == nil, pendingMix == nil,
              !sleepAtTrackEnd, let i = index, let upcoming,
              upcoming.index == QueueOrder.next(after: i, count: queue.count, repeat: repeatMode),
              upcoming.index != i, queue.indices.contains(upcoming.index),
              queue[upcoming.index].id == upcoming.track.id else { return }
        let alreadyHandled = queuedItem != nil
        let url = alreadyHandled ? nil : upcoming.localFile
            ?? upcoming.torrent.flatMap { session.localFileURL(for: $0.matcher, infoHash: $0.candidate.infoHash) }
        if automix, let url, !alreadyHandled, let current = playing, current.url.isFileURL, url.isFileURL,
           watchAutoMix(from: current, to: upcoming, url: url) { return }
        // In seconds of real time: the fade runs on the wall clock.
        let remaining = duration > 0 ? max(0, duration - elapsed) : nil
        switch TransitionPolicy.plan(crossfade: crossfade, remaining: remaining, duration: duration,
                                     nextReady: url != nil, alreadyHandled: alreadyHandled) {
        case .wait:
            break
        case .enqueue:
            guard let url else { return }
            let item = makeItem(url)
            player.insert(item, after: player.currentItem)
            queuedItem = item
        case .crossfade(let seconds):
            guard let url else { return }
            startCrossfade(to: upcoming, url: url, over: seconds)
        }
    }

    /// AutoMix's part of the transition watch: analyses both files once, then
    /// starts the mix a few seconds before its exit. False: no plan, the
    /// usual crossfade or gapless follows.
    private func watchAutoMix(from current: (url: URL, track: Track), to upcoming: Upcoming, url: URL) -> Bool {
        let key = "\(current.track.id)>\(upcoming.track.id)"
        guard let autoMix, autoMix.key == key else {
            if autoMixTask == nil || self.autoMix?.key != key {
                self.autoMix = (key, nil)
                autoMixTask?.cancel()
                let outgoing = current.url
                autoMixTask = Task { [weak self] in
                    let plan = await Task.detached(priority: .utility) { () -> AutoMixPlan? in
                        guard let out = AudioAnalyzer.analyze(file: outgoing, from: -60, seconds: 60),
                              let inc = AudioAnalyzer.analyze(file: url, from: 0, seconds: 45) else { return nil }
                        return AutoMixPlanner.plan(outgoing: out.analysis, outgoingDuration: out.duration, incoming: inc.analysis)
                    }.value
                    guard let self, !Task.isCancelled, self.autoMix?.key == key else { return }
                    self.autoMix = (key, plan)
                    self.autoMixTask = nil
                    if let plan { log.info("AutoMix \(String(describing: plan.style), privacy: .public): exit \(plan.exit, privacy: .public) s, entry \(plan.entry, privacy: .public) s, rate \(plan.rate, privacy: .public)") }
                }
                return true
            }
            return autoMixTask != nil
        }
        if autoMixTask != nil { return true }
        guard let plan = autoMix.plan else { return false }
        let now = player.currentTime().seconds
        guard now.isFinite else { return true }
        // Missed (a seek, a pause): the usual transition.
        if now > plan.exit + 0.5 { return false }
        if now >= plan.exit - 4 { prepareAutoMix(plan, to: upcoming, url: url) }
        return true
    }

    /// Prerolls the next track at its entry and starts it on the host clock
    /// when the outgoing one reaches the exit downbeat.
    private func prepareAutoMix(_ plan: AutoMixPlan, to upcoming: Upcoming, url: URL) {
        let incoming = AVQueuePlayer()
        // Required by setRate(_:time:atHostTime:).
        incoming.automaticallyWaitsToMinimizeStalling = false
        let incomingBass = BassControl()
        incomingBass.gainDB = plan.mix(at: 0).incomingBassDB
        let item = makeItem(url, bass: incomingBass)
        item.audioTimePitchAlgorithm = .spectral
        incoming.volume = 0
        incoming.insert(item, after: nil)
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.startAutoMix(plan, incoming: incoming, item: item, bass: incomingBass, upcoming: upcoming) }
        }
        pendingMix = (incoming, work)
        let entry = CMTime(seconds: plan.entry, preferredTimescale: 44100)
        Task { [weak self] in
            // Seek and preroll need a ready player (preroll throws otherwise).
            for _ in 0..<60 where incoming.status != .readyToPlay || item.status != .readyToPlay {
                try? await Task.sleep(for: .milliseconds(50))
            }
            guard let self, self.pendingMix?.player === incoming else { return }
            guard incoming.status == .readyToPlay, item.status == .readyToPlay,
                  await incoming.seek(to: entry, toleranceBefore: .zero, toleranceAfter: .zero),
                  self.pendingMix?.player === incoming else {
                if self.pendingMix?.player === incoming { self.finishFade() }
                return
            }
            _ = await withCheckedContinuation { (done: CheckedContinuation<Bool, Never>) in
                incoming.preroll(atRate: Float(plan.rate)) { done.resume(returning: $0) }
            }
            guard self.pendingMix?.player === incoming else { return }
            // Both on the host clock: the incoming downbeat lands on the outgoing one.
            let hostNow = CMClockGetTime(CMClockGetHostTimeClock())
            let outTime = self.player.currentTime().seconds
            let rate = max(Double(self.player.rate), 0.5)
            let delay = (plan.exit - outTime) / rate
            if delay > 0.02 {
                incoming.setRate(Float(plan.rate), time: entry,
                                 atHostTime: CMTimeAdd(hostNow, CMTime(seconds: delay, preferredTimescale: 1_000_000_000)))
            } else {
                // Late by a little: the incoming track starts as far in.
                incoming.setRate(Float(plan.rate), time: CMTime(seconds: plan.entry - delay * plan.rate, preferredTimescale: 44100),
                                 atHostTime: hostNow)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + max(0, delay), execute: work)
        }
    }

    /// The incoming track has started: it becomes the current one, and the
    /// overlap (volumes, bass swap, tempo glide) runs on the wall clock.
    private func startAutoMix(_ plan: AutoMixPlan, incoming: AVQueuePlayer, item: AVPlayerItem, bass incomingBass: BassControl, upcoming: Upcoming) {
        guard pendingMix?.player === incoming else { return }
        pendingMix = nil
        let outgoing = player
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = nil
        fadingOut = outgoing
        fadingBass = bass
        bass = incomingBass
        attach(incoming)
        incoming.automaticallyWaitsToMinimizeStalling = false
        adopt(upcoming, item: item)
        let start = ProcessInfo.processInfo.systemUptime
        fadeTimer?.invalidate()
        fadeTimer = Timer.scheduledTimer(withTimeInterval: 0.03, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let t = ProcessInfo.processInfo.systemUptime - start
                let mix = plan.mix(at: t / plan.length)
                self.fadingOut?.volume = mix.outgoing
                self.fadingBass?.gainDB = mix.outgoingBassDB
                self.player.volume = mix.incoming
                self.bass.gainDB = mix.incomingBassDB
                let rate = Float(plan.incomingRate(after: t))
                if self.phase == .playing, abs(self.player.rate - rate) > 0.0005 { self.player.rate = rate }
                if t >= plan.length, let fadingOut = self.fadingOut {
                    fadingOut.pause()
                    fadingOut.removeAllItems()
                    self.fadingOut = nil
                    self.fadingBass = nil
                }
                if t >= plan.length + plan.recovery { self.finishFade() }
            }
        }
    }

    private func startCrossfade(to upcoming: Upcoming, url: URL, over seconds: TimeInterval) {
        let incoming = AVQueuePlayer()
        let item = makeItem(url)
        incoming.volume = 0
        incoming.insert(item, after: nil)
        incoming.play()
        let outgoing = player
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = nil
        fadingOut = outgoing
        attach(incoming)
        adopt(upcoming, item: item)
        let start = ProcessInfo.processInfo.systemUptime
        fadeTimer?.invalidate()
        fadeTimer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let progress = (ProcessInfo.processInfo.systemUptime - start) / seconds
                let gains = TransitionPolicy.gains(progress: progress)
                self.fadingOut?.volume = gains.outgoing
                self.player.volume = gains.incoming
                if progress >= 1 { self.finishFade() }
            }
        }
    }

    /// Ends a crossfade at once: the previous track stops, the new one at full volume.
    private func finishFade() {
        fadeTimer?.invalidate()
        fadeTimer = nil
        if let fadingOut {
            fadingOut.pause()
            fadingOut.removeAllItems()
            self.fadingOut = nil
        }
        if let pendingMix {
            pendingMix.work.cancel()
            pendingMix.player.pause()
            pendingMix.player.removeAllItems()
            self.pendingMix = nil
        }
        fadingBass = nil
        bass.gainDB = 0
        player.volume = 1
        if player.rate != 0, player.rate != 1 { player.rate = 1 }
        player.automaticallyWaitsToMinimizeStalling = true
    }

    /// Forgets the queued next item and any crossfade (a new track is loaded).
    private func clearTransition() {
        finishFade()
        autoMixTask?.cancel()
        autoMixTask = nil
        autoMix = nil
        queuedItem = nil
        upcoming = nil
    }

    /// The next track has started from its file (gapless or crossfade): it
    /// becomes the current one, and the engine follows (switch, promotion),
    /// so the track after it gets prepared.
    private func adopt(_ upcoming: Upcoming, item: AVPlayerItem) {
        let i = upcoming.index
        queuedItem = nil
        self.upcoming = nil
        index = i
        elapsed = 0
        clipStart = 0
        clipEnd = nil
        duration = upcoming.track.duration
        if let url = (item.asset as? AVURLAsset)?.url { playing = (url, upcoming.track) }
        LibraryStore.shared.update { $0.recordPlay(self.current ?? upcoming.track) }
        ScrobbleCenter.shared.trackStarted(self.current ?? upcoming.track)
        StatsStore.shared.trackStarted(self.current ?? upcoming.track)
        stall.reset()
        fallback.reset()
        cancelYouTubeLookup()
        cancelYouTubeRefresh()
        cancelYouTubeFileBuild()
        setYouTube(nil)
        observe(item)
        phase = .playing
        loadTask?.cancel()
        if let video = upcoming.youtube {
            // From its YouTube file: nothing to stream.
            sourceName = YouTubeSource.sourceName
            setYouTube((video.title, video.codec))
            currentSource = nil
            streamStatus = .init()
            if let stream = video.stream { YouTubeOnlyStore.shared.record(trackId: upcoming.track.id, stream: stream) }
            updateNowPlaying()
            prefetchNext(after: i, release: nil)
            return
        }
        guard let torrent = upcoming.torrent else {
            // Downloaded: nothing to stream.
            sourceName = Self.offlineSourceName
            currentSource = nil
            streamStatus = .init()
            updateNowPlaying()
            prefetchNext(after: i, release: nil)
            return
        }
        sourceName = torrent.candidate.name
        isTorrent = true
        chosenTorrent[torrent.release.id] = torrent.candidate
        PlayedSourcesStore.shared.record(trackId: upcoming.track.id, release: torrent.release,
                                         listed: torrent.listed,
                                         candidate: torrent.candidate)
        YouTubeOnlyStore.shared.forget(trackId: upcoming.track.id)
        currentSource = (torrent.release, torrent.candidate)
        updateNowPlaying()
        loadTask = Task { [weak self] in
            guard let self else { return }
            _ = try? await self.session.start(magnet: torrent.candidate.magnet, infoHash: torrent.candidate.infoHash,
                                              matcher: torrent.matcher) { [weak self] status in
                self?.streamStatus = status
            }
            guard !Task.isCancelled, self.index == i else { return }
            self.prefetchNext(after: i, release: torrent.release)
        }
    }

    /// The periodic time observer follows the current player.
    private func attach(_ newPlayer: AVQueuePlayer) {
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        player = newPlayer
        player.allowsExternalPlayback = true
        player.automaticallyWaitsToMinimizeStalling = true
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.5, preferredTimescale: 600), queue: .main) { [weak self] time in
            MainActor.assumeIsolated { self?.tick(time) }
        }
    }

    private func watchStall() {
        if let deadline = sleepDeadline, Date() >= deadline {
            sleepDeadline = nil
            if phase == .playing { togglePlayPause() }
        }
        watchEnd()
        watchTransition()
        // While the track loads (nothing playing yet): its torrents against YouTube.
        watchArbitration()
        guard playing != nil, let i = index, youtubeRefresh == nil else { return }
        let waiting = phase == .playing && player.timeControlStatus == .waitingToPlayAtSpecifiedRate
        let action = stall.tick(now: ProcessInfo.processInfo.systemUptime, waiting: waiting, failed: itemFailed,
                                downloading: streamStatus.downloadSpeed > 0)
        if let source = currentSource, clipEnd == nil,
           fallback.tick(now: ProcessInfo.processInfo.systemUptime, waiting: waiting && elapsed > 0.5,
                         speed: streamStatus.downloadSpeed,
                         bitrate: QualityFallback.bitrate(of: source.torrent, release: source.release)) == .lighter {
            switchToLighterSource(source, at: i)
        }
        switch action {
        case .none:
            break
        case .reopen:
            // YouTube's HLS URLs expire: fresh ones, at the same position.
            if youtubeHLS != nil { reopenYouTube(at: i) } else { openItem(at: elapsed) }
        case .fail:
            let failure = itemFailure ?? "Lecture bloquée : la source ne répond plus."
            // A YouTube file that does not play: built again next time.
            if isYouTube, youtubeHLS == nil, let file = playing?.url, file.isFileURL,
               file.deletingLastPathComponent().standardizedFileURL == YouTubeAudioFiles.directory.standardizedFileURL {
                log.error("YouTube file \(file.lastPathComponent, privacy: .public) does not play: deleted")
                try? FileManager.default.removeItem(at: file)
            }
            // A torrent or a direct source: the rest of the track from YouTube, if it has it.
            if !resumeFromYouTube(at: i, failure: failure) { giveUp(on: i, message: failure) }
        }
    }

    /// The track playing cannot go on: greyed, then the next one after a moment.
    private func giveUp(on i: Int, message: String) {
        playing = nil
        clearTransition()
        player.removeAllItems()
        unavailable.insert(queue[i].id)
        phase = .failed(message)
        if !hasNext { endLoadingTask() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            guard let self, self.index == i, self.hasNext else { return }
            self.next()
        }
    }

    /// The swarm does not keep up with this torrent: a lighter one of the release
    /// (MP3 for a FLAC, say), from the same position, for the rest of the release too.
    private func switchToLighterSource(_ source: (release: Release, torrent: TorrentCandidate), at i: Int) {
        Task {
            let candidates = await resolver.candidates(for: source.release).map(\.candidate)
            guard index == i, let rate = QualityFallback.bitrate(of: source.torrent, release: source.release),
                  let light = QualityFallback.lighter(than: source.torrent, among: candidates, release: source.release)
            else { return }
            print("Stream too slow for \(source.torrent.name): \(light.name) instead")
            bitrateCap[source.release.id] = 0.6 * rate
            chosenTorrent[source.release.id] = light
            resumeAt = (queue[i].id, elapsed)
            load(i)
        }
    }

    private func tooHeavy(_ candidate: TorrentCandidate, of release: Release) -> Bool {
        guard let cap = bitrateCap[release.id], let rate = QualityFallback.bitrate(of: candidate, release: release) else { return false }
        return rate > cap
    }

    /// An item for `url`, pitch kept when the speed changes, through the equalizer.
    private func makeItem(_ url: URL, bass: BassControl? = nil) -> AVPlayerItem {
        if let stream = youtubeHLS, stream.url == url {
            // YouTube's HLS (its file could not be built): the signing client's headers on
            // every request. No equalizer (an HLS asset has no audio track to tap) and no
            // ReplayGain read (it would fetch the playlist, not a file's tags).
            return AVPlayerItem(asset: AVURLAsset(url: url, options: ["AVURLAssetHTTPHeaderFieldsKey": stream.headers]))
        }
        let item = AVPlayerItem(url: url)
        EqualizerTap.attach(to: item, url: url, box: EqualizerStore.shared.box, bass: bass ?? self.bass)
        return item
    }

    /// Prepares the next track again after repeat, shuffle or the sleep timer
    /// changed which one follows: a queued item that no longer comes next is dropped.
    private func refreshUpcoming() {
        prepareTask?.cancel()
        lookaheadTask?.cancel()
        if let queuedItem {
            player.remove(queuedItem)
            self.queuedItem = nil
        }
        upcoming = nil
        guard let i = index, playing != nil else { return }
        prefetchNext(after: i, release: currentSource?.release)
    }

    private func tick(_ time: CMTime) {
        guard player.currentItem != nil, time.seconds.isFinite else { return }
        let position = max(0, time.seconds - clipStart)
        // Heard time for scrobbling: small steps forward only, not seeks.
        let step = position - elapsed
        if phase == .playing, step > 0, step < 1.5 {
            ScrobbleCenter.shared.heard(step)
            StatsStore.shared.heard(step)
        }
        elapsed = position
    }

    // MARK: System integration

    private func configureAudioSession() {
        #if os(iOS) || os(tvOS)
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default, policy: .longFormAudio)
        try? AVAudioSession.sharedInstance().setActive(true)
        #endif
    }

    private func beginLoadingTask() {
        #if os(iOS) || os(tvOS)
        guard loadingTask == .invalid else { return }
        loadingTask = UIApplication.shared.beginBackgroundTask(withName: "Echo.loadTrack") { [weak self] in
            MainActor.assumeIsolated { self?.endLoadingTask() }
        }
        #endif
    }

    private func endLoadingTask() {
        #if os(iOS) || os(tvOS)
        guard loadingTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(loadingTask)
        loadingTask = .invalid
        #endif
    }

    /// Calls and other interruptions pause, and resume when the system allows;
    /// headphones unplugged pause.
    private func observeAudioSession() {
        #if os(iOS) || os(tvOS)
        let center = NotificationCenter.default
        center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            let info = note.userInfo ?? [:]
            let type = (info[AVAudioSessionInterruptionTypeKey] as? UInt).flatMap(AVAudioSession.InterruptionType.init)
            let options = AVAudioSession.InterruptionOptions(rawValue: info[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0)
            MainActor.assumeIsolated {
                guard let self else { return }
                switch type {
                case .began:
                    if self.phase == .playing {
                        self.player.pause()
                        self.phase = .paused
                        self.pausedByInterruption = true
                        self.updateNowPlaying()
                    }
                case .ended:
                    if self.pausedByInterruption, options.contains(.shouldResume) {
                        try? AVAudioSession.sharedInstance().setActive(true)
                        self.togglePlayPause()
                    }
                    self.pausedByInterruption = false
                default:
                    break
                }
            }
        }
        center.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] note in
            let reason = (note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt).flatMap(AVAudioSession.RouteChangeReason.init)
            guard reason == .oldDeviceUnavailable else { return }
            MainActor.assumeIsolated {
                if self?.phase == .playing { self?.togglePlayPause() }
            }
        }
        #endif
    }

    private func configureRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated { if self?.phase == .paused { self?.togglePlayPause() } }
            return .success
        }
        center.pauseCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated { if self?.phase == .playing { self?.togglePlayPause() } }
            return .success
        }
        center.togglePlayPauseCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated { self?.togglePlayPause() }
            return .success
        }
        center.nextTrackCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated { self?.next() }
            return .success
        }
        center.previousTrackCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated { self?.previous() }
            return .success
        }
        center.changeRepeatModeCommand.addTarget { [weak self] event in
            guard let e = event as? MPChangeRepeatModeCommandEvent else { return .commandFailed }
            MainActor.assumeIsolated {
                switch e.repeatType {
                case .off: self?.repeatMode = .off
                case .one: self?.repeatMode = .one
                case .all: self?.repeatMode = .all
                @unknown default: break
                }
            }
            return .success
        }
        center.changeShuffleModeCommand.addTarget { [weak self] event in
            guard let e = event as? MPChangeShuffleModeCommandEvent else { return .commandFailed }
            MainActor.assumeIsolated {
                guard let self else { return }
                if (e.shuffleType != .off) != self.isShuffled { self.toggleShuffle() }
            }
            return .success
        }
        updateRemoteModes()
        center.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let e = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            MainActor.assumeIsolated { self?.seek(to: e.positionTime) }
            return .success
        }
    }

    private func updateRemoteModes() {
        let center = MPRemoteCommandCenter.shared()
        switch repeatMode {
        case .off: center.changeRepeatModeCommand.currentRepeatType = .off
        case .all: center.changeRepeatModeCommand.currentRepeatType = .all
        case .one: center.changeRepeatModeCommand.currentRepeatType = .one
        }
        center.changeShuffleModeCommand.currentShuffleType = isShuffled ? .items : .off
    }

    private func updateNowPlaying() {
        #if os(iOS)
        WidgetBridge.update(track: current, isPlaying: phase == .playing)
        #endif
        guard let track = current else {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            return
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = [
            MPMediaItemPropertyTitle: track.title,
            MPMediaItemPropertyArtist: track.artistLine,
            MPMediaItemPropertyAlbumTitle: track.releaseTitle ?? "",
            MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: elapsed,
            MPNowPlayingInfoPropertyPlaybackRate: phase == .playing ? 1.0 : 0.0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: 1.0,
        ]
        ArtworkLoader.shared.nowPlayingArtwork(for: track.artworkURL) { artwork in
            guard self.current?.id == track.id, let artwork else { return }
            MPNowPlayingInfoCenter.default().nowPlayingInfo?[MPMediaItemPropertyArtwork] = artwork
        }
    }
}

/// The first of several results handed to one waiting continuation (a build or
/// its deadline); the later ones are dropped.
@MainActor
private final class FirstResult<Value> {
    private var continuation: CheckedContinuation<Value, Never>?
    private var early: Value?
    private var done = false

    func wait(_ continuation: CheckedContinuation<Value, Never>) {
        if done, let early {
            self.early = nil
            continuation.resume(returning: early)
        } else {
            self.continuation = continuation
        }
    }

    func resume(_ value: Value) {
        guard !done else { return }
        done = true
        if let continuation {
            self.continuation = nil
            continuation.resume(returning: value)
        } else {
            early = value
        }
    }
}
