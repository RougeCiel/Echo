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

    private(set) var queue: [Track] = [] {
        didSet { stateDirty = true }
    }
    private(set) var index: Int? {
        didSet { stateDirty = true }
    }
    private(set) var phase: Phase = .idle {
        didSet {
            #if os(macOS)
            // On every change to or from playing (a failure, a stall), not only with Now Playing.
            if (phase == .playing) != (oldValue == .playing) { updatePlaybackState() }
            #endif
            // Paused or stopped: the position to come back to is saved now, not in 10 s.
            if phase == .paused || phase == .idle { stateDirty = true }
        }
    }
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
    /// Tracks that failed to play in the queue playing now (`unavailable` is
    /// the whole session's, and guesses ahead too): whether anything the
    /// listener asked for still may play (`nothingAskedForPlays`).
    @ObservationIgnored private var failedInQueue: Set<String> = []

    /// AutoMix (`AutoMixPlanner`) or AutoMix DJ (`DJTransition`) between
    /// downloaded or cached tracks; the crossfade setting covers the others.
    var transitionMode = TransitionMode.stored(UserDefaults.standard.string(forKey: "playback.transition"),
                                               oldAutomix: UserDefaults.standard.bool(forKey: "playback.automix")) {
        didSet {
            guard transitionMode != oldValue else { return }
            UserDefaults.standard.set(transitionMode.rawValue, forKey: "playback.transition")
            // The switch it replaces, for an older version installed again.
            UserDefaults.standard.set(transitionMode.beatmatches, forKey: "playback.automix")
            guard transitionMode == .dj || oldValue == .dj, !dj.isBridging else { return }
            dj.cancel()
            // A track queued gapless would leave the new mode out.
            refreshUpcoming()
        }
    }
    /// Echo's own output level (0…1), under the system volume: what the
    /// volume bar sets when the route takes no volume from apps (some
    /// Bluetooth speakers and headsets, where only the device's buttons move
    /// the system's). 1 otherwise. Multiplies every fade.
    var outputGain: Float = 1 {
        didSet {
            // A fade under way reads it at each step. A second player waiting to start does not play yet.
            guard outputGain != oldValue, fadeTimer == nil else { return }
            player.volume = outputGain
            dj.setVolume(outputGain)
        }
    }
    /// The volume bar found that the current output takes no volume from
    /// apps. Both reset when the output device changes.
    var volumeRefused = false
    #if os(macOS)
    /// Where the Mac keeps `outputGain` between launches.
    static let volumeKey = "player.volume"
    #endif
    @ObservationIgnored private var outputDevices: [String] = []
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
    private(set) var radioName: String? {
        didSet { stateDirty = true }
    }
    /// Its catalog id: what the radio keeps coming back to as it grows.
    @ObservationIgnored private var radioArtistId: String?
    /// Tracks autoplay appended (by id): "add to queue" goes before them, and
    /// the queue shows them apart.
    private(set) var autoplayIds: Set<String> = [] {
        didSet { stateDirty = true }
    }
    /// A radio is being put together (`startRadio`).
    private(set) var isStartingRadio = false
    /// The queue is in shuffled order; `originalQueue` keeps the order to go back to.
    private(set) var isShuffled = false {
        didSet { stateDirty = true }
    }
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
    /// « Enchaîner » working out its order.
    @ObservationIgnored private var flowTask: Task<Void, Never>?
    /// The next track, prerolled and set to start on the outgoing one's downbeat.
    @ObservationIgnored private var pendingMix: (player: AVQueuePlayer, work: DispatchWorkItem)?
    /// The AutoMix item playing with its tempo curve baked in (its time runs
    /// ahead of its file's during the glide), or the DJ item, on two tracks.
    @ObservationIgnored private var tempoMap: (item: AVPlayerItem, map: ItemTimeMap)?
    /// AutoMix DJ's transitions, and the track the one under way leads to.
    @ObservationIgnored private let dj = DJTransition(box: EqualizerStore.shared.box)
    @ObservationIgnored private var djNext: Upcoming?
    /// The level AutoMix DJ gave the track playing, in dB: kept when its own file is opened again.
    @ObservationIgnored private var trimDB: Float = 0
    /// Where the last mix entered the track playing (0: from its start).
    @ObservationIgnored private var enteredAt: TimeInterval = 0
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
    /// Stalls of the current item, and the player's state during a fade: with
    /// `automaticallyWaitsToMinimizeStalling` off, the stall watch sees neither.
    @ObservationIgnored private var stalledObserver: NSObjectProtocol?
    @ObservationIgnored private var controlObservation: NSKeyValueObservation?
    /// The torrent picked per release, so the rest of the album stays on it.
    @ObservationIgnored private var chosenTorrent: [String: TorrentCandidate] = [:]
    /// The current track's release and torrent, to prepare the next track again
    /// when repeat or shuffle changes which one it is.
    @ObservationIgnored private var currentSource: (release: Release, torrent: TorrentCandidate)?
    /// The torrent file the current track streams from (the local server),
    /// for AutoMix: its analysis reads that file once complete.
    @ObservationIgnored private var streamedFile: (trackId: String, matcher: TrackFileMatcher, infoHash: String)?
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
    /// The queue saved at the last launch, paused, no source loaded yet: its
    /// sound loads on the first Play (`resumeRestored`).
    @ObservationIgnored private var isRestored = false
    /// The restored track had played before the relaunch: in the history already.
    @ObservationIgnored private var restoredWasCounted = false
    /// The restored track loading after that first Play: `counted`, it is not
    /// added to the history again (`startPlayback`).
    @ObservationIgnored private var restoredPlay: (trackId: String, counted: Bool)?
    /// The queue or the player's state changed since the last save (`persistIfNeeded`).
    @ObservationIgnored private var stateDirty = false
    /// The position last saved; -1: none.
    @ObservationIgnored private var savedPosition: TimeInterval = -1
    /// YouTube, looked up alongside the track's torrents: it races them (the
    /// first ready plays), and plays when nothing else does.
    @ObservationIgnored private var youtubeLookup: YouTubeLookup?
    /// The load's race (`SourceRace`): which of its torrents, YouTube or a direct source plays.
    @ObservationIgnored private var race = SourceRace()
    /// Bumped by every load, adoption and stop: work started for an older one is dropped.
    @ObservationIgnored private var generation = 0
    /// YouTube's side of the race: its lookup, file and play; true once YouTube plays.
    @ObservationIgnored private var youtubeContender: (generation: Int, task: Task<Bool, Never>)?
    /// SoundCloud's side of the race, when it is on (`startSoundCloudContender`).
    @ObservationIgnored private var soundCloudContender: (generation: Int, task: Task<Bool, Never>)?
    /// The load whose SoundCloud match turned out not to play (a preview, blocked): not asked again.
    @ObservationIgnored private var soundCloudUnplayable: Int?
    /// The torrent of the track YouTube plays (modes 1 and 2): still searched, or downloading behind it.
    @ObservationIgnored private var behind: BackgroundTorrent?
    /// The torrent downloading behind YouTube: its progress (0…1), for the source line. nil: none.
    private(set) var torrentBehindProgress: Float?
    /// The next track's YouTube file, built as a backup of its torrent, and for which track.
    @ObservationIgnored private var backupTask: Task<Void, Never>?
    @ObservationIgnored private var backupFor: (index: Int, trackId: String)?
    /// The next track's torrent is being searched (`prefetchNext`): its YouTube
    /// backup waits for it until near the end.
    @ObservationIgnored private var nextTorrentSearch: (index: Int, trackId: String, token: Int)?
    @ObservationIgnored private var searchToken = 0
    #if os(tvOS)
    /// When the remote last toggled play / pause (`togglePlayPauseFromRemote`).
    @ObservationIgnored private var lastRemoteToggle: TimeInterval = -1
    #endif
    /// A move to the torrent (mode 2) is prerolling or fading: a seek ends it.
    @ObservationIgnored private var switchingSource = false
    /// The YouTube stream playing as HLS (the fallback when its file cannot be
    /// built): its headers go with every item opened on it, and its URLs expire.
    /// nil when YouTube plays from its local file, like any file.
    @ObservationIgnored private var youtubeHLS: YouTubeStream?
    /// The loading track's YouTube file being built (`YouTubeAudioFiles`).
    @ObservationIgnored private var youtubeFileBuild: YouTubeFileBuild?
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
    /// YouTube, or SoundCloud that won the race: what plays while the track's torrent
    /// downloads behind it (modes 1 and 2), switched to or resumed from.
    /// Not once playback moved to that torrent (`isTorrent`), nor Bandcamp or a download.
    var playsStandIn: Bool { isYouTube || isSoundCloudStandIn }
    /// SoundCloud won the race and plays (its torrent may download behind it).
    var isSoundCloudStandIn: Bool {
        race.winner == .direct && !isTorrent && (sourceName?.hasPrefix(SoundCloudSource.sourceName) ?? false)
    }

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
        var index: Int
        let track: Track
        /// From a torrent: its release, torrent and file.
        var torrent: (release: Release, candidate: TorrentCandidate, matcher: TrackFileMatcher, listed: Track)?
        /// Downloaded: its file (never a range of an image, which loads as usual).
        var offlineURL: URL?
        /// From YouTube: its built file and video. `stream`: found by a fresh
        /// search without a torrent, remembered once it plays (`YouTubeOnlyStore`);
        /// nil when it already was. `backup`: built as a backup of its torrent
        /// (taken only when that torrent is not complete near the end).
        var youtube: (file: URL, videoId: String, title: String, codec: String, stream: YouTubeStream?, backup: Bool)?
        /// The file the transition picked (`NextSource`): kept, AutoMix analysed it.
        var committed: URL?
    }

    /// The torrent of the track YouTube plays, searched or downloading behind it
    /// (modes 1 and 2): cached for next time, or switched to (mode 2).
    private struct BackgroundTorrent {
        let generation: Int
        /// Its track; where it is in the queue is looked up (`position(of:generation:)`):
        /// shuffle and a radio started from it move it.
        let trackId: String
        struct Found {
            let release: Release
            let listed: Track
            let candidate: TorrentCandidate
            let matcher: TrackFileMatcher
            let range: (start: TimeInterval, end: TimeInterval?)?
            let rangeFromSheet: Bool
            let streamURL: URL
        }
        /// nil: its search or race still runs.
        var found: Found?
        /// Mode 2: its file's length, read once complete.
        var length: TimeInterval?
        var measuring = false
        /// Mode 2: not aligned with YouTube (or failing to preroll): stays on YouTube.
        var refused = false
        var attempts = 0
        var lastStatus = TorrentStreamSession.Status()
    }

    init(resolver: SourceResolver = .shared, catalog: any MusicCatalog = Catalog.shared) {
        self.resolver = resolver
        self.catalog = catalog
        dj.delegate = self
        attach(player)
        UserDefaults.standard.removeObject(forKey: "playback.rate")
        configureAudioSession()
        observeAudioSession()
        configureRemoteCommands()
        #if os(macOS)
        // The level left last time (`VolumeSlider` keeps it), before
        // anything plays, whichever view shows first.
        if let stored = UserDefaults.standard.object(forKey: Self.volumeKey) as? Double {
            outputGain = Float(min(max(stored, 0), 1))
            player.volume = outputGain
        }
        #endif
        // Here, not in a view: CarPlay, a widget or a shortcut may wake the app without a window.
        restoreState()
        stallTimer = Self.timer(every: 1) { [weak self] in
            MainActor.assumeIsolated {
                self?.watchStall()
                self?.persistIfNeeded()
            }
        }
    }

    // MARK: Queue

    func play(_ tracks: [Track], startAt start: Int = 0) {
        guard tracks.indices.contains(start) else { return }
        flowTask?.cancel()
        flowTask = nil
        radioTask?.cancel()
        isStartingRadio = false
        extendTask?.cancel()
        extendTask = nil
        radioName = nil
        radioArtistId = nil
        autoplayIds = []
        // A new queue: its tracks are all tried again, even those that failed before.
        failedInQueue = []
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

    /// « Enchaîner »: plays `tracks` so each leads into the next, close in
    /// tempo, energy and key (`FlowOrder`), shuffle off. Uses what is known now:
    /// the page asked Deezer for the tempos when it opened (`TempoStore.warm`).
    func playFlowing(_ tracks: [Track]) {
        guard !tracks.isEmpty else { return }
        flowTask?.cancel()
        let tempos = TempoStore.shared.tempos
        let (library, settings) = (LibraryStore.shared.library, TasteStore.shared.settings)
        flowTask = Task { [weak self] in
            // A thousand tracks take a moment: off the main actor.
            let ordered = await Task.detached(priority: .userInitiated) {
                FlowOrder.order(tracks, tempos: tempos, library: library, settings: settings)
            }.value
            guard let self, !Task.isCancelled else { return }
            self.flowTask = nil
            self.playInOrder(ordered)
        }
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
        let indexBefore = index
        if isShuffled {
            let restored = QueueOrder.unshuffled(queue, original: originalQueue, current: index) { $0.id }
            queue = restored.items
            index = restored.current
            originalQueue = []
        } else {
            originalQueue = queue
            var generator = SystemRandomNumberGenerator()
            // What was played stays behind the current track ("previous" goes back to it).
            queue = QueueOrder.shuffledUpcoming(queue, after: index, using: &generator)
        }
        isShuffled.toggle()
        // Still loading at an index that moved (shuffle off): its load holds the old one,
        // started again at the new one. Shuffle on keeps the index: the load goes on and
        // prepares the next track from the new order once it plays.
        if playing == nil, phase.isLoading, let i = index, i != indexBefore { load(i) } else { refreshUpcoming() }
        updateRemoteModes()
    }

    func cycleRepeat() { repeatMode = repeatMode.next }

    /// Pauses after `minutes`; nil turns the sleep timer off.
    func setSleepTimer(minutes: Int?) {
        // A deadline does not change which track comes next: only the end-of-track stop does.
        let atTrackEnd = sleepAtTrackEnd
        sleepAtTrackEnd = false
        sleepDeadline = minutes.map { Date().addingTimeInterval(TimeInterval($0) * 60) }
        if atTrackEnd { refreshUpcoming() }
    }

    /// Pauses when the current track ends.
    func sleepAfterCurrentTrack() {
        sleepDeadline = nil
        sleepAtTrackEnd = true
        refreshUpcoming()
    }

    /// The remote's Play/Pause (the command center's, and on tvOS the focused view's
    /// `onPlayPauseCommand`). On Apple TV one press of the Siri Remote may come both
    /// ways, and the second toggle would undo the first: within 0.3 s, it is the same press.
    func togglePlayPauseFromRemote() {
        #if os(tvOS)
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastRemoteToggle >= 0.3 else { return }
        lastRemoteToggle = now
        #endif
        togglePlayPause()
    }

    func togglePlayPause() {
        dj.settleHandOver()
        finishFade()
        switch phase {
        case .playing: player.pause(); phase = .paused
        case .paused:
            if isRestored, let i = index { resumeRestored(at: i); return }
            phase = .playing
            // YouTube's HLS paused past its URLs' expiry: fresh ones first (a file does not expire).
            if isYouTube, let i = index, let stream = youtubeHLS, stream.expires <= Date() { reopenYouTube(at: i) } else { player.play() }
        default: break
        }
        updateNowPlaying()
    }

    func next() {
        guard let i = index else { return }
        dj.settleHandOver()
        // The next track is being mixed in: straight to its drop. Not a skip, this one was ending.
        if let bridge = dj.bridge, dj.isBridging {
            player.seek(to: CMTime(seconds: bridge.drop, preferredTimescale: 44100), toleranceBefore: .zero, toleranceAfter: .zero)
            dj.reachDrop()
            player.play()
            return
        }
        // Left within its first 30 s while it played: a sign of taste. Not
        // while it was still loading (the listener may just be impatient), nor
        // restored and never played since the relaunch.
        if let track = current, phase == .playing || phase == .paused, !isRestored, elapsed >= 1, elapsed < 30, duration > 60 {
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
            log.info("Track end: \(self.queue[n].title, privacy: .public) loaded (\(self.queuedItem == nil ? "nothing queued" : "queued item not adopted", privacy: .public))")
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
        let library = LibraryStore.shared.library
        let hidden = Set(TasteStore.shared.settings.hiddenArtists.map(\.id))
        radioTask = Task { [weak self] in
            // An imported song's artist has no catalog id: found by name.
            var artistId = artist.id
            if artistId.isEmpty || artistId.contains(":") {
                let exact = try? await catalog.matchArtist(name: artist.name)
                let loose = exact == nil ? try? await catalog.matchArtistLoosely(name: artist.name) : nil
                artistId = (exact ?? loose)?.id ?? ""
            }
            let known = await Task.detached { Recommender.known(library) }.value
            let tracks = artistId.isEmpty ? []
                : await Autoplay.pool(seeds: [artistId], widening: true, known: known, hidden: hidden, catalog: catalog)
            guard let self, !Task.isCancelled else { return }
            self.isStartingRadio = false
            let lead = first.map { [$0] } ?? []
            // Started from a track, its artist was just heard: straight to the others.
            let picked = Autoplay.discover(tracks, excluding: lead, seed: artistId, known: known, hidden: hidden)
            // No radio for this artist: a track asked for still plays; the queue
            // playing is left as it is.
            guard !picked.isEmpty || (first != nil && self.current?.id != first?.id) else { return }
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
                // Still loading: its load holds the old index, started again at 0.
                if self.playing == nil, self.phase.isLoading { self.load(0) } else { self.refreshUpcoming() }
            } else {
                self.play(lead + picked)
            }
            self.radioName = picked.isEmpty ? nil : artist.name
            self.radioArtistId = picked.isEmpty ? nil : artistId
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
        // A radio stays around its artist; the last ones heard make it drift.
        let heard = Autoplay.seeds(from: queue, upTo: i).filter { $0 != radioArtistId }
        let seeds = Array(([radioArtistId].compactMap { $0 } + heard).prefix(3))
        guard !seeds.isEmpty else { return nil }
        let catalog = self.catalog
        let library = LibraryStore.shared.library
        // « Ne plus recommander », but the artist the radio was asked for.
        let hidden = Set(TasteStore.shared.settings.hiddenArtists.map(\.id)).subtracting([radioArtistId].compactMap { $0 })
        let task = Task { [weak self] in
            let known = await Task.detached { Recommender.known(library) }.value
            // One artist to go on (an album ending): its neighbours too.
            let tracks = await Autoplay.pool(seeds: seeds, widening: seeds.count == 1, known: known, hidden: hidden, catalog: catalog)
            guard let self, !Task.isCancelled else { return }
            self.extendTask = nil
            self.append(Autoplay.discover(tracks, excluding: self.queue, known: known, hidden: hidden))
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
        log.info("Play next: \(tracks.map(\.title).joined(separator: ", "), privacy: .public)")
        insert(tracks) { _ in QueueEdit.nextSlot(current: index) }
    }

    /// Queues `tracks` after those to come (before what autoplay added), or
    /// plays them when nothing plays.
    func addToQueue(_ tracks: [Track]) {
        guard !tracks.isEmpty else { return }
        guard current != nil else { play(tracks); return }
        log.info("Add to queue: \(tracks.map(\.title).joined(separator: ", "), privacy: .public)")
        insert(tracks) { queue in QueueEdit.laterSlot(in: queue, current: index) { autoplayIds.contains($0.id) } }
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

    /// Inserts `tracks` at the slot `slotIn` gives for the queue without its
    /// copies still to come: a single track already queued moves there (as in
    /// Music) rather than playing twice.
    private func insert(_ tracks: [Track], at slotIn: ([Track]) -> Int) {
        editQueue {
            #if !os(tvOS)
            // One track only: an album or a playlist is inserted whole, as before (removing
            // its copies to come would replay, or reorder, what the queue already holds).
            if tracks.count == 1 {
                let ids = Set(tracks.map(\.id))
                let kept = QueueEdit.removingUpcoming(queue, current: index) { ids.contains($0.id) }
                if kept.count != queue.count {
                    queue = kept
                    if isShuffled { originalQueue = QueueEdit.trimmed(originalQueue, toMatch: queue) { $0.id } }
                }
            }
            #endif
            let slot = slotIn(queue)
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
        if nextTrackId != next {
            let title = index.flatMap { QueueOrder.next(after: $0, count: queue.count, repeat: repeatMode) }.map { queue[$0].title }
            log.info("Queue edited: next is now \(title ?? "nothing", privacy: .public)")
            refreshUpcoming()
        }
        extendIfNeeded()
    }

    func seek(to seconds: TimeInterval) {
        // A move to the torrent prerolled at the old position: dropped, tried again at the next tick.
        if switchingSource { finishFade() }
        dj.settleHandOver()
        // The outgoing track, already in its mix: from its own file.
        if dj.isBridging { returnToOutgoing(at: seconds); return }
        dj.seeked()
        // Into an AutoMix item's tempo curve (Previous within its first seconds):
        // it would play its lead of silence, then the start stretched. A plain
        // item at rate 1 instead; the mix, if still on, ends. A DJ item does not
        // hold its track before the drop: from its file too.
        if let map = tempoMap, map.item === player.currentItem, let end = map.map.reopensBefore, clipStart + seconds < end {
            if fadeTimer != nil { finishFade() }
            tempoMap = nil
            log.info("Seek to \(seconds, privacy: .public) s before the mix's end: reopened from its file")
            openItem(at: seconds)
            elapsed = seconds
            updateNowPlaying()
            return
        }
        player.seek(to: CMTime(seconds: itemSeconds(clipStart + seconds), preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        // Still loading a track to resume (a lighter source, a restored queue): it starts there instead.
        if playing == nil, let resume = resumeAt, resume.trackId == current?.id { resumeAt = (resume.trackId, seconds) }
        elapsed = seconds
        updateNowPlaying()
    }

    func stop() {
        loadTask?.cancel()
        prepareTask?.cancel()
        lookaheadTask?.cancel()
        generation += 1
        cancelContenders()
        behind = nil
        torrentBehindProgress = nil
        cancelYouTubeLookup()
        cancelYouTubeRefresh()
        cancelYouTubeFileBuild()
        clearTransition()
        player.removeAllItems()
        session.cancel(deleteData: false)
        isRestored = false
        restoredPlay = nil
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

    // MARK: Saved state

    /// The queue saved last time, paused where it was: nothing loads (no
    /// network, no torrent) until the first Play.
    private func restoreState() {
        guard let saved = PlaybackStateStore.shared.load() else { return }
        queue = saved.queue
        index = saved.index
        isShuffled = saved.isShuffled
        originalQueue = saved.originalQueue
        autoplayIds = Set(saved.autoplayIds)
        radioName = saved.radio?.name
        radioArtistId = saved.radio?.artistId
        duration = saved.duration > 0 ? saved.duration : saved.queue[saved.index].duration
        elapsed = saved.position
        phase = .paused
        isRestored = true
        // Started before the relaunch (at 0 it was still loading, or the next one after a track's end).
        restoredWasCounted = saved.position > 0
        stateDirty = false
        savedPosition = saved.position
        log.info("Restored \(saved.queue.count, privacy: .public) tracks, paused at \(Int(saved.position), privacy: .public) s of \(saved.queue[saved.index].title, privacy: .public)")
        updateRemoteModes()
        updateNowPlaying()
    }

    /// The first Play after a restore: the track loads, from where it was.
    private func resumeRestored(at i: Int) {
        let track = queue[i]
        let offset = elapsed
        let length = duration
        // Before `load`, which keeps it for this track.
        if offset > 0 { resumeAt = (track.id, offset) }
        restoredPlay = (track.id, restoredWasCounted)
        load(i)
        // The scrub bar stays where it was while it loads (a set's length may be unknown to the catalog).
        elapsed = offset
        if duration <= 0 { duration = length }
        updateNowPlaying()
    }

    /// Saves at most once a second when the queue changes, every 10 s while playing.
    private func persistIfNeeded() {
        guard stateDirty || abs(elapsed - savedPosition) >= (phase == .playing ? 10 : 1) else { return }
        persistNow()
    }

    /// Saves the queue and position now (the app leaving the foreground, quitting).
    func persistNow(synchronously: Bool = false) {
        guard stateDirty || elapsed != savedPosition else {
            // Nothing new: the write under way still ends before the app does.
            if synchronously { PlaybackStateStore.shared.finishWrites() }
            return
        }
        stateDirty = false
        savedPosition = elapsed
        let radio: PlaybackSnapshot.Radio?
        if let name = radioName, let id = radioArtistId { radio = .init(name: name, artistId: id) } else { radio = nil }
        let snapshot = PlaybackSnapshot.make(queue: queue, index: index, elapsed: elapsed, duration: duration,
                                             pendingResume: resumeAt, isShuffled: isShuffled, originalQueue: originalQueue,
                                             autoplayIds: autoplayIds, radio: radio)
        PlaybackStateStore.shared.save(snapshot, synchronously: synchronously)
    }

    // MARK: Loading

    private func load(_ i: Int) {
        loadTask?.cancel()
        prepareTask?.cancel()
        lookaheadTask?.cancel()
        // The torrent prepared ahead stays only for this track or the one after it
        // (a reload of the same track); another one would download for nothing.
        if let up = upcoming, queue.indices.contains(up.index), queue[up.index].id == up.track.id,
           up.index == i || up.index == QueueOrder.next(after: i, count: queue.count, repeat: repeatMode) {
            session.cancelPrepared(keeping: up.torrent?.candidate.infoHash)
        } else {
            session.cancelPrepared()
        }
        generation += 1
        cancelContenders()
        behind = nil
        torrentBehindProgress = nil
        race = SourceRace(mode: SourceSettings.shared.startMode)
        // This track's YouTube backup still being built (skipped to it): left to finish, its
        // contender joins that build (`YouTubeAudioFiles`) instead of starting it over.
        if let b = backupFor, b.index == i, queue.indices.contains(i), queue[i].id == b.trackId {
            backupTask = nil
            backupFor = nil
        }
        clearTransition()
        player.removeAllItems()
        isRestored = false
        // A restored track loaded again while it loads (shuffle, radio) keeps its marker, like `resumeAt`.
        if restoredPlay?.trackId != queue[i].id { restoredPlay = nil }
        // A position to resume of another track (skipped to while it loaded): dropped.
        if let resume = resumeAt, resume.trackId != queue[i].id { resumeAt = nil }
        index = i
        elapsed = 0
        clipStart = 0
        clipEnd = nil
        trimDB = 0
        enteredAt = 0
        playing = nil
        stall.reset()
        fallback.reset()
        cancelYouTubeLookup()
        cancelYouTubeFileBuild()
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
                markFailed(track.id)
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
        // A YouTube set: its HLS audio, streamed (a file of hours is never built), no catalog and no torrent.
        if YouTubeSet.videoId(of: track) != nil {
            session.cancel(deleteData: false)
            phase = .buffering(0)
            let stream = SourceSettings.shared.youtubeFallback ? await YouTubeSource.shared.stream(for: track) : nil
            guard let stream else {
                guard !Task.isCancelled, index == i else { return }
                markFailed(track.id)
                phase = .failed(SourceSettings.shared.youtubeFallback
                    ? "Ce set ne se lit pas sur YouTube pour le moment."
                    : "Ce set vient de YouTube, désactivé dans Réglages › Sources.")
                if !hasNext { endLoadingTask() }
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                if !Task.isCancelled, index == i, hasNext { next() }
                return
            }
            guard !Task.isCancelled, index == i else { return }
            playYouTubeHLS(stream, track: track, at: i)
            return
        }
        // A SoundCloud track from a search: its AAC (as a file) or MP3, no catalog and no torrent.
        if let id = SoundCloudTrack.id(of: track) {
            session.cancel(deleteData: false)
            phase = .buffering(0)
            guard let (url, codec) = await soundCloudMedia(id: id, track: track) else {
                guard !Task.isCancelled, index == i else { return }
                // Removed since, or kept for subscribers: YouTube may have it.
                if SourceSettings.shared.youtubeFallback, let stream = await YouTubeSource.shared.stream(for: track),
                   !Task.isCancelled, index == i {
                    await playFromYouTube(stream, track: track, at: i)
                    return
                }
                guard !Task.isCancelled, index == i else { return }
                markFailed(track.id)
                phase = .failed("Ce titre n'est plus lisible sur SoundCloud (retiré, ou réservé aux abonnés).")
                if !hasNext { endLoadingTask() }
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                if !Task.isCancelled, index == i, hasNext { next() }
                return
            }
            guard !Task.isCancelled, index == i else { return }
            sourceName = "\(SoundCloudSource.sourceName) · \(codec)"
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
            _ = race.ready(.youtube, now: ProcessInfo.processInfo.systemUptime)
            playYouTubeFile(file, title: known.title, codec: known.codec, track: track, at: i)
            return
        }
        // A torrent on disk or prepared starts in about a second.
        let cached = PlayedSourcesStore.shared.entry(for: track.id).map {
            StreamCache.isCached($0.candidate.infoHash) && !tooHeavy($0.candidate, of: $0.release)
        } ?? false
        let prepared = track.releaseId.flatMap { chosenTorrent[$0] }.map {
            session.canReuse($0.infoHash) || StreamCache.isCached($0.infoHash)
        } ?? false
        if youtubeMayPlay(track) {
            // YouTube gives such a torrent a head start.
            if cached || prepared { race.holdForKnownTorrent(now: ProcessInfo.processInfo.systemUptime) }
            // YouTube races the torrents from now on: the first ready plays.
            startYouTubeContender(track, at: i)
        }
        // SoundCloud too (AAC 160): not for a torrent about to start, it would only search.
        if !cached, !prepared { startSoundCloudContender(track, at: i) }
        await streamTorrents(track, at: i)
    }

    /// Where the track loaded by `g` is in the queue now: it moves when the queue is
    /// reordered around it (shuffle, a radio started from it). nil: another load since.
    private func position(of trackId: String, generation g: Int) -> Int? {
        guard generation == g, let i = index, queue.indices.contains(i), queue[i].id == trackId else { return nil }
        return i
    }

    /// The track's torrents: on disk, its release's, other releases'. The first ready
    /// plays unless YouTube already does (then `SourceRace.mode`). Past them, if nothing
    /// plays: a direct source, else YouTube once ready, else the track is skipped.
    private func streamTorrents(_ track: Track, at i: Int) async {
        let g = generation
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
                // Searched afresh below; YouTube no longer waits for it.
                if generation == g { race.releaseHold() }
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
                if generation == g { race.releaseHold() }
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
            // Where the track is now: behind YouTube, shuffle or a radio may have moved it
            // (while it loads, they load it again: a new generation).
            guard let i = position(of: track.id, generation: g) else { return }
            var conclusive = false
            if let searched { conclusive = await resolver.foundNothing(for: searched.id) }
            guard generation == g, !Task.isCancelled else { return }
            let noTorrent = YouTubeFilePolicy.foundNoTorrent(raced: torrentRaced, error: error, conclusive: conclusive)
            race.torrentsEnded()
            if race.winner == .youtube || race.winner == .direct {
                // YouTube or SoundCloud plays already (modes 1 and 2): its torrents found nothing this time.
                behind = nil
                torrentBehindProgress = nil
                rememberYouTubeOnly(track, noTorrent: noTorrent)
                // The next track's torrent, held while these were searched.
                if playing != nil { prefetchNext(after: i, release: nil) }
                return
            }
            // No torrent plays it: a direct source (Bandcamp, SoundCloud, hearthis) or YouTube,
            // the first ready.
            if await playFromDirectSource(track, at: i) { return }
            if await youtubeOutcome(track, at: i, remember: noTorrent) { return }
            let youtubeHasNone = youtubeMayPlay(track) ? await YouTubeSource.shared.knowsNoVideo(of: track) : false
            guard generation == g, index == i, !Task.isCancelled else { return }
            markFailed(track.id)
            if track.releaseId == nil {
                // An imported song the catalog lacks: YouTube is its source.
                phase = .failed(SourceSettings.shared.youtubeFallback
                                ? "Ce titre n'a pas été trouvé sur YouTube pour le moment."
                                : "Ce titre se lit depuis YouTube : activez YouTube dans Réglages › Sources.")
            } else if youtubeMayPlay(track), !Self.isDeviceFailure(error) {
                // YouTube failed too: said so, the torrent's own error ("no peer") hid it.
                phase = .failed(youtubeHasNone
                                ? DownloadManager.DownloadFailure.nowhere(track.title).localizedDescription
                                : "Aucune source pour « \(track.title) » : aucun torrent ne le lit et YouTube ne répond pas pour l'instant. Réessayez plus tard.")
            } else {
                phase = .failed(error.localizedDescription)
            }
            // Nothing the listener asked for plays: the failure stays shown, autoplay does not
            // follow with songs they did not ask for.
            let stopHere = nothingAskedForPlays
            if !hasNext || stopHere { endLoadingTask() }
            if stopHere { return }
            // Skip to the next track after a moment, like a dead link in a playlist.
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            if !Task.isCancelled, generation == g, index == i, hasNext { next() }
        }
    }

    /// Plays `track` from one of `release`'s torrents (`listed`: the track as the release
    /// lists it); throws when none of them plays it. YouTube playing already, the torrent
    /// ready is kept behind it (modes 1 and 2) instead.
    private func play(_ track: Track, at i: Int, from release: Release, listed: Track) async throws {
        let g = generation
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
        // Where a fresh ranking starts in the pool: its best batch gets the full metadata wait.
        var freshStart = 0
        var searched = pool.count != 1 || chosenTorrent[release.id] == nil
        while next < pool.count || !searched {
            if next >= pool.count {
                // The torrent on disk failed: the others.
                searched = true
                let tried = Set(pool.map(\.infoHash))
                pool += try await ranked(release).filter { !tried.contains($0.infoHash) }
                freshStart = next
                guard next < pool.count else { break }
            }
            try Task.checkCancellation()
            // The torrent playing or prepared resumes alone; others race, a few at a time:
            // the first one ready plays.
            let batch = session.canReuse(pool[next].infoHash)
                ? [pool[next]] : Array(pool[next..<min(next + Self.raceWidth, pool.count)])
            let metadataTimeout: TimeInterval = next == freshStart ? 25 : Self.laterRaceMetadataTimeout
            next += batch.count
            // Shown while nothing plays; behind YouTube, the source line stays YouTube's.
            if race.winner == nil {
                phase = .connecting(peers: 0)
                sourceName = batch[0].name
                isTorrent = true
            }
            torrentRaced = true
            do {
                var links: [(magnet: String, infoHash: String)] = []
                for c in batch { links.append((await StreamCache.startLink(for: c), c.infoHash)) }
                try Task.checkCancellation()
                let result = try await session.race(links, matcher: matcher, metadataTimeout: metadataTimeout) { [weak self] status in
                    guard let self, self.generation == g else { return }
                    // Behind YouTube (modes 1 and 2): its progress, not the source's.
                    if self.playsStandIn {
                        self.behind?.lastStatus = status
                        if self.behind != nil { self.torrentBehindProgress = status.totalProgress }
                        return
                    }
                    self.streamStatus = status
                    guard self.phase.isLoading else { return }
                    self.phase = status.hasMetadata ? .buffering(Double(status.bufferingProgress)) : .connecting(peers: status.peers)
                }
                for i in result.missing { await discard(batch[i], of: release) }
                try Task.checkCancellation()
                let candidate = batch[result.winner]
                let range = await clipRange(for: track, matcher: matcher, release: release)
                try Task.checkCancellation()
                guard generation == g else { throw CancellationError() }
                switch race.ready(.torrent, now: ProcessInfo.processInfo.systemUptime) {
                case .play:
                    cancelContenders()
                    sourceName = candidate.name
                    isTorrent = true
                    chosenTorrent[release.id] = candidate
                    currentSource = (release, candidate)
                    rememberSource(trackId: track.id, release: release, listed: listed, candidate: candidate)
                    YouTubeOnlyStore.shared.forget(trackId: track.id)
                    // A file already complete on disk (the cache, a prefetch) plays from it:
                    // AVPlayer sees its end, which a stream from the local server does not
                    // always post (watchEnd), so the next track follows without a gap.
                    let local = range == nil ? session.localFileURL(for: matcher, infoHash: candidate.infoHash) : nil
                    startPlayback(local ?? result.url, track: track, range: range?.clip)
                    streamedFile = (track.id, matcher, candidate.infoHash)
                    prefetchNext(after: i, release: release)
                case .keepInBackground, .switchWhenComplete:
                    // YouTube plays: this torrent downloads on behind it, cached for next time
                    // (played from it then, lossless), or switched to once complete (mode 2).
                    chosenTorrent[release.id] = candidate
                    rememberSource(trackId: track.id, release: release, listed: listed, candidate: candidate)
                    YouTubeOnlyStore.shared.forget(trackId: track.id)
                    if behind?.generation != g { behind = BackgroundTorrent(generation: g, trackId: track.id) }
                    behind?.found = .init(release: release, listed: listed, candidate: candidate, matcher: matcher,
                                          range: range?.clip, rangeFromSheet: range?.fromSheet ?? false, streamURL: result.url)
                    torrentBehindProgress = behind?.lastStatus.totalProgress ?? 0
                    log.info("Torrent \(candidate.name, privacy: .public) ready behind YouTube for \(track.title, privacy: .public)")
                    // The next track's torrent, held until this one was known (from where the
                    // track is now: shuffle or a radio may have moved it).
                    if playing != nil, let at = position(of: track.id, generation: g) { prefetchNext(after: at, release: release) }
                case .drop, .wait:
                    // Mode 3: YouTube plays the whole track (normally stopped before).
                    session.cancelCurrent()
                }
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

    /// Whether every track the listener queued failed in this queue (autoplay's aside; a
    /// radio goes on). Failures of an earlier queue do not count: played again, its
    /// tracks are tried again.
    private var nothingAskedForPlays: Bool {
        radioName == nil && queue.allSatisfy { autoplayIds.contains($0.id) || failedInQueue.contains($0.id) }
    }

    /// The track could not play: greyed for the session, and counted for this queue.
    private func markFailed(_ id: String) {
        unavailable.insert(id)
        failedInQueue.insert(id)
    }

    /// A failure of the device, not of the sources (the torrent engine's own error: a
    /// full disk): said as is, not hidden by « YouTube ne répond pas ».
    private static func isDeviceFailure(_ error: Error) -> Bool {
        if case TorrentStreamSession.StreamError.engine = error { return true }
        return false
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

    /// What plays a SoundCloud track, and its codec: its AAC built into a local file
    /// like YouTube's (equalizer, normalization, crossfade), streamed as HLS when the
    /// build fails or for a long set; its MP3 streamed. nil when it no longer plays.
    private func soundCloudMedia(id: String, track: Track) async -> (URL, String)? {
        switch await SoundCloudSource.shared.stream(id: id) {
        case .progressive(let url): return (url, "MP3 128 kbit/s")
        case .hls(let stream):
            if (stream.duration ?? 0) <= Self.soundCloudFileLimit,
               let file = try? await YouTubeAudioFiles.shared.file(for: stream, track: track) {
                return (file, stream.codecLabel)
            }
            return (stream.url, stream.codecLabel)
        case nil: return nil
        }
    }

    /// Longer (a DJ set): its HLS streams, no file built first.
    static let soundCloudFileLimit: TimeInterval = 20 * 60

    /// Plays `track` from a direct source: SoundCloud first (AAC 160), else Bandcamp
    /// (MP3 128), hearthis; false when none has it, or YouTube was ready first.
    private func playFromDirectSource(_ track: Track, at i: Int) async -> Bool {
        let g = generation
        guard let release = try? await resolver.release(for: track), !Task.isCancelled, generation == g, index == i else { return false }
        let listed = release.tracks.first { $0.id == track.id } ?? track
        var order = DirectSources.SoundCloudOrder.first
        // SoundCloud raced already: its outcome, not asked twice.
        if let contender = soundCloudContender, contender.generation == g {
            if race.winner == nil { _ = await contender.task.value }
            guard !Task.isCancelled, generation == g, index == i else { return false }
            // SoundCloud or YouTube plays already. Else asked again (its match is cached):
            // its MP3 or stream, not taken in the race, beats nothing.
            if let winner = race.winner { return winner == .direct }
            if soundCloudUnplayable == g { order = .skip }
        }
        var found: (url: URL, source: String)?
        while found == nil {
            guard let hit = await DirectSources.stream(for: listed, in: release, soundCloud: order),
                  !Task.isCancelled, generation == g, index == i else { return false }
            if let id = SoundCloudSource.id(ofPlaceholder: hit.url) {
                let media = await soundCloudMedia(id: id, track: track)
                guard !Task.isCancelled, generation == g, index == i else { return false }
                if let (url, codec) = media {
                    found = (url, hit.source + " · \(codec)")
                } else if order == .first {
                    // Found but not playable (preview, blocked, 404): the other sources.
                    order = .skip
                } else {
                    return false
                }
            } else {
                found = hit
            }
        }
        guard let (url, source) = found else { return false }
        guard race.ready(.direct, now: ProcessInfo.processInfo.systemUptime) == .play else { return false }
        cancelContenders()
        session.cancel(deleteData: false)
        sourceName = source
        currentSource = nil
        streamStatus = .init()
        YouTubeOnlyStore.shared.forget(trackId: track.id)
        startPlayback(url, track: track)
        prefetchNext(after: i, release: nil)
        return true
    }

    // MARK: YouTube fallback

    /// A catalog track YouTube may stand in for (setting on; not a site's track).
    private func youtubeMayPlay(_ track: Track) -> Bool {
        SourceSettings.shared.youtubeFallback && !track.isFromSite
    }

    /// Starts looking `track` up on YouTube, unless it already is for that slot.
    private func lookUpYouTube(_ track: Track, at i: Int) {
        guard youtubeMayPlay(track) else { return }
        if let lookup = youtubeLookup, lookup.trackId == track.id, lookup.index == i { return }
        youtubeLookup?.task.cancel()
        let task = Task { [weak self] () -> YouTubeStream? in
            let found = await YouTubeSource.shared.stream(for: track)
            // Kept to remember the video (`YouTubeOnlyStore`) without waiting on the task.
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
    /// `YouTubeFilePolicy.fileWait` at most; else from its HLS stream. Its torrents
    /// have failed (or the source failed mid-track): they stop.
    private func playFromYouTube(_ stream: YouTubeStream, track: Track, at i: Int, remember: Bool = false) async {
        guard index == i else { return }
        behind = nil
        torrentBehindProgress = nil
        // The torrents stop: the file downloads alone (the next track's prepared one goes on).
        session.cancelCurrent()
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
        restartIfOtherLength(stream, track: track)
        log.info("YouTube: \(stream.videoId, privacy: .public) (\(stream.kind.rawValue, privacy: .public)) for \(track.title, privacy: .public)")
        if let file {
            playYouTubeFile(file, title: stream.title, codec: stream.codecLabel, track: track, at: i)
        } else {
            playYouTubeHLS(stream, track: track, at: i)
        }
    }

    /// An official video of another length (an intro): the failed source's position
    /// means nothing in it, the track starts over.
    private func restartIfOtherLength(_ stream: YouTubeStream, track: Track) {
        if let resume = resumeAt, resume.trackId == track.id, stream.kind == .officialVideo, let length = stream.duration,
           abs(length - track.duration) > max(4, 0.03 * track.duration) {
            resumeAt = (track.id, 0)
        }
    }

    /// Plays `track` from YouTube's HLS stream: its file could not be built in time,
    /// or it is a set (always streamed). Without equalizer nor normalization; the
    /// build goes on, for the next time. `keepTorrents`: its torrents go on behind it (modes 1 and 2).
    private func playYouTubeHLS(_ stream: YouTubeStream, track: Track, at i: Int, keepTorrents: Bool = false) {
        guard index == i else { return }
        if YouTubeSet.videoId(of: track) != nil {
            log.info("YouTube set \(stream.videoId, privacy: .public): HLS stream")
        } else {
            log.error("YouTube file of \(stream.videoId, privacy: .public) not ready: HLS stream instead")
        }
        stall.reset()
        fallback.reset()
        if !keepTorrents { session.cancelCurrent() }
        sourceName = YouTubeSource.sourceName
        currentSource = nil
        streamStatus = .init()
        setYouTube((stream.title, stream.codecLabel), hls: stream)
        startPlayback(stream.url, track: track)
        prefetchNext(after: i, release: nil)
    }

    /// Plays `track` from its YouTube file, like any local file. `keepTorrents`:
    /// its torrents go on behind it (modes 1 and 2), else they stop.
    private func playYouTubeFile(_ file: URL, title: String, codec: String, track: Track, at i: Int, keepTorrents: Bool = false) {
        guard index == i else { return }
        // A new source: the reopens spent on the one that failed do not count against it.
        stall.reset()
        fallback.reset()
        if !keepTorrents { session.cancelCurrent() }
        sourceName = YouTubeSource.sourceName
        currentSource = nil
        streamStatus = .init()
        setYouTube((title, codec))
        startPlayback(file, track: track)
        prefetchNext(after: i, release: nil)
    }

    /// YouTube's side of the race: its stream looked up, its file built (its HLS when
    /// the build fails or takes over `YouTubeFilePolicy.fileWait`), then played if
    /// nothing plays yet. True once YouTube plays.
    private func startYouTubeContender(_ track: Track, at i: Int) {
        guard youtubeMayPlay(track) else { return }
        lookUpYouTube(track, at: i)
        guard let lookup = youtubeLookup else { return }
        let g = generation
        youtubeContender?.task.cancel()
        let task = Task { [weak self] () -> Bool in
            guard let stream = await lookup.task.value, let self, !Task.isCancelled,
                  self.generation == g, self.race.winner == nil, SourceSettings.shared.youtubeFallback else { return false }
            var file = self.mayBuildFile(of: stream.videoId)
                ? await self.firstResult(of: self.buildYouTubeFile(stream, track: track, at: i), within: YouTubeFilePolicy.fileWait) : nil
            // Turned off in Réglages › Sources meanwhile: the torrents only.
            while !Task.isCancelled, self.generation == g, SourceSettings.shared.youtubeFallback {
                switch self.race.ready(.youtube, now: ProcessInfo.processInfo.systemUptime) {
                case .play:
                    // Built meanwhile (the head start, a slow build): its file rather than the HLS.
                    file = file ?? YouTubeAudioFiles.shared.cachedFile(videoId: stream.videoId)
                    self.youtubeWon(stream, file: file, track: track, at: i)
                    return true
                case .wait(let seconds):
                    // Asked again: a known torrent that fails lifts the hold.
                    try? await Task.sleep(for: .seconds(min(seconds, 0.5)))
                default:
                    // A torrent or a direct source plays.
                    return false
                }
            }
            return false
        }
        youtubeContender = (g, task)
    }

    private func cancelYouTubeContender() {
        youtubeContender?.task.cancel()
        youtubeContender = nil
    }

    private func cancelSoundCloudContender() {
        soundCloudContender?.task.cancel()
        soundCloudContender = nil
    }

    /// Another source plays, or the track is left: YouTube and SoundCloud stop racing.
    private func cancelContenders() {
        cancelYouTubeContender()
        cancelSoundCloudContender()
    }

    /// SoundCloud's side of the race (when on): the track matched in its release, its
    /// AAC 160 built into a file (equalizer, transitions), played if nothing plays yet.
    /// Once matched, YouTube (AAC 128) waits a moment for it (`SourceRace.directHold`).
    /// Not when a torrent on disk or prepared starts the track in about a second.
    private func startSoundCloudContender(_ track: Track, at i: Int) {
        guard SourceSettings.shared.soundCloud, !track.isFromSite else { return }
        let g = generation
        soundCloudContender?.task.cancel()
        let task = Task { [weak self] () -> Bool in
            guard let self, let release = try? await self.resolver.release(for: track),
                  !Task.isCancelled, self.generation == g, self.race.winner == nil else { return false }
            let listed = release.tracks.first { $0.id == track.id } ?? track
            guard let id = await SoundCloudSource.shared.match(for: listed, in: release),
                  !Task.isCancelled, self.generation == g, self.race.winner == nil else { return false }
            self.race.holdForDirect(now: ProcessInfo.processInfo.systemUptime)
            let media = await self.soundCloudMedia(id: id, track: track)
            guard !Task.isCancelled, self.generation == g else { return false }
            // Better than YouTube only as its AAC file (equalizer, transitions); its MP3 128
            // or a bare HLS stream only when YouTube is off (or after the torrents, below).
            if media == nil { self.soundCloudUnplayable = g }
            guard let (url, codec) = media, url.isFileURL && !codec.hasPrefix("MP3") || !self.youtubeMayPlay(track) else {
                // A preview, blocked, or no better: YouTube no longer waits for it.
                self.race.releaseDirectHold()
                return false
            }
            guard self.race.ready(.direct, now: ProcessInfo.processInfo.systemUptime) == .play else { return false }
            self.soundCloudWon(url: url, codec: codec, track: track, at: i)
            return true
        }
        soundCloudContender = (g, task)
    }

    /// SoundCloud answered first: it plays. The torrents go on behind it (modes 1
    /// and 2, as behind YouTube) or stop (mode 3).
    private func soundCloudWon(url: URL, codec: String, track: Track, at i: Int) {
        guard index == i else { return }
        cancelYouTubeContender()
        let keep = race.mode.keepsTorrent
        if race.torrentPending {
            if keep {
                if behind?.generation != generation { behind = BackgroundTorrent(generation: generation, trackId: track.id) }
            } else {
                loadTask?.cancel()
                loadTask = nil
            }
        }
        if !keep { session.cancel(deleteData: false) }
        let keepTorrents = keep && race.torrentPending
        log.info("SoundCloud first for \(track.title, privacy: .public) (\(codec, privacy: .public))")
        stall.reset()
        fallback.reset()
        if !keepTorrents { session.cancelCurrent() }
        sourceName = "\(SoundCloudSource.sourceName) · \(codec)"
        currentSource = nil
        streamStatus = .init()
        setYouTube(nil)
        YouTubeOnlyStore.shared.forget(trackId: track.id)
        startPlayback(url, track: track)
        prefetchNext(after: i, release: nil)
    }

    /// YouTube answered first: it plays. The torrents go on behind it (modes 1 and 2)
    /// or stop (mode 3).
    private func youtubeWon(_ stream: YouTubeStream, file: URL?, track: Track, at i: Int) {
        cancelSoundCloudContender()
        let keep = race.mode.keepsTorrent
        if race.torrentPending {
            if keep {
                if behind?.generation != generation { behind = BackgroundTorrent(generation: generation, trackId: track.id) }
            } else {
                // The torrent search and race stop with their task.
                loadTask?.cancel()
                loadTask = nil
            }
        }
        if !keep { session.cancel(deleteData: false) }
        // Its torrents still searched or raced go on (modes 1 and 2); ended, whatever still
        // streams (the previous track's torrent) stops, as it would for any YouTube play.
        let keepTorrents = keep && race.torrentPending
        log.info("YouTube first for \(track.title, privacy: .public): \(stream.videoId, privacy: .public) (\(stream.kind.rawValue, privacy: .public))")
        restartIfOtherLength(stream, track: track)
        if let file {
            playYouTubeFile(file, title: stream.title, codec: stream.codecLabel, track: track, at: i, keepTorrents: keepTorrents)
        } else {
            playYouTubeHLS(stream, track: track, at: i, keepTorrents: keepTorrents)
        }
    }

    /// Whether YouTube plays the track, once its torrents failed: at once if it won,
    /// else once its contender ends; without one (the setting turned on mid-load),
    /// the plain lookup. `remember`: the search found no torrent (`YouTubeOnlyStore`).
    private func youtubeOutcome(_ track: Track, at i: Int, remember: Bool) async -> Bool {
        let g = generation
        if race.winner == nil, let contender = youtubeContender, contender.generation == g { _ = await contender.task.value }
        guard generation == g, !Task.isCancelled else { return false }
        if race.winner == .youtube {
            rememberYouTubeOnly(track, noTorrent: remember)
            return true
        }
        guard youtubeMayPlay(track), race.ready(.youtube, now: ProcessInfo.processInfo.systemUptime) == .play else { return false }
        return await playFromYouTube(track, at: i, remember: remember)
    }

    /// YouTube plays a track whose search found no torrent: remembered, its file
    /// plays next time without the search.
    private func rememberYouTubeOnly(_ track: Track, noTorrent: Bool) {
        guard noTorrent, isYouTube, let lookup = youtubeLookup, lookup.trackId == track.id, let stream = lookup.found else { return }
        YouTubeOnlyStore.shared.record(trackId: track.id, stream: stream)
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
        // An AutoMix item is a composition of its file.
        urls.append(Self.fileURL(of: fadingOut?.currentItem))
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
    /// How long the torrents raced after a first batch failed wait for their metadata
    /// (the first batch, and the first after the torrent on disk failed: 25 s). Ranked lower, often dead (stale seeder counts): the full
    /// wait only delayed the fallback (YouTube, the failure message) past 30 s.
    nonisolated static let laterRaceMetadataTimeout: TimeInterval = 15

    /// A torrent that does not hold the release's track: not offered again.
    private func discard(_ candidate: TorrentCandidate, of release: Release) async {
        await resolver.discard(candidate.infoHash, for: release.id)
        PlayedSourcesStore.shared.forget(infoHash: candidate.infoHash, releaseId: release.id)
        if chosenTorrent[release.id]?.infoHash == candidate.infoHash { chosenTorrent[release.id] = nil }
    }

    /// Prepares the next track while this one plays: its file prefetched when
    /// it is in the same torrent, else its own torrent started ahead of time
    /// (rate-limited until the current file is complete); with YouTube on, its
    /// YouTube file built as a backup (`NextSource` picks at the transition).
    private func prefetchNext(after i: Int, release: Release?) {
        prepareTask?.cancel()
        defer { lookAhead(after: i) }
        // The queue may run out soon: autoplay fetches more, so the last track gets prepared too.
        extendIfNeeded()
        // This track's own torrent still searched behind YouTube: the next one's waits for it
        // (the same torrent added twice would join it as a guest). Called again once it is known.
        let holdTorrent = behind.map { $0.generation == generation && $0.found == nil } ?? false
        // Repeat one replays the file playing: nothing to prepare. Nor when the
        // sleep timer stops at the end of this track.
        guard !sleepAtTrackEnd, let n = QueueOrder.next(after: i, count: queue.count, repeat: repeatMode), n != i else {
            dropPrepared(holdTorrent: holdTorrent)
            return
        }
        let next = queue[n]
        // What was prepared for another track goes; for this one it stays (its backup, its torrent).
        if let up = upcoming, up.index != n || up.track.id != next.id { upcoming = nil }
        if let b = backupFor, b.index != n || b.trackId != next.id { cancelBackup() }
        guard !next.isFromSite else {
            dropPrepared(holdTorrent: holdTorrent)
            return
        }
        if let offline = DownloadManager.shared.localTrack(id: next.id) {
            if offline.range == nil { setUpcoming(n, next) { $0.offlineURL = offline.url } }
            dropPrepared(holdTorrent: holdTorrent)
            return
        }
        // No torrent last time: from its YouTube file, gapless or crossfaded in like a download's.
        let youtubeOnly = youtubeMayPlay(next) ? YouTubeOnlyStore.shared.entry(for: next.id) : nil
        if let known = youtubeOnly, let file = YouTubeAudioFiles.shared.cachedFile(videoId: known.videoId) {
            setUpcoming(n, next) { $0.youtube = (file, known.videoId, known.title, known.codec, nil, false) }
            dropPrepared(holdTorrent: holdTorrent)
            return
        }
        // Its YouTube file is built alongside its torrent, taken if that torrent is not
        // complete near the end. Not when its torrent is in the cache, nor for the next
        // track of the album whose torrent plays (prefetched in the same swarm).
        let cached = PlayedSourcesStore.shared.entry(for: next.id).map { StreamCache.isCached($0.candidate.infoHash) } ?? false
        let sameRelease = release.map { next.releaseId == $0.id } ?? false
        if youtubeOnly == nil, !cached, !sameRelease {
            prepareBackup(next, at: n, after: i)
        } else if cached || sameRelease {
            // Started before its torrent was known (YouTube first, `release` nil then): no longer needed.
            cancelBackup()
            if let up = upcoming, up.index == n, let video = up.youtube, video.backup, up.committed != video.file {
                upcoming?.youtube = nil
            }
        }
        let g = generation
        prepareTask = Task { [weak self] in
            guard let self else { return }
            // Its file no longer cached: built again.
            if youtubeOnly != nil {
                await self.prepareYouTube(next, at: n, after: i, generation: g, remember: false)
                return
            }
            guard !holdTorrent else { return }
            self.searchToken += 1
            let token = self.searchToken
            self.nextTorrentSearch = (n, next.id, token)
            defer { if self.nextTorrentSearch?.token == token { self.nextTorrentSearch = nil } }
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
                let chosen = self.chosenTorrent[nextRelease.id].flatMap { self.tooHeavy($0, of: nextRelease) ? nil : $0 }
                let sameAlbum = release.map { next.releaseId == $0.id } ?? false
                if let chosen, known != nil || sameAlbum
                    || StreamCache.isCached(chosen.infoHash) || self.session.canReuse(chosen.infoHash) {
                    // On disk, or the album's torrent playing: it starts at once, nothing better to fetch.
                    candidate = chosen
                } else if let best = ReleaseMatching.prefetchOrder(await self.resolver.candidates(for: nextRelease))
                            .map(\.candidate).first(where: { !self.tooHeavy($0, of: nextRelease) }) {
                    // Minutes ahead: the best encoding among well-seeded torrents, not the
                    // first one ready (that is for the track started now).
                    candidate = best
                } else if let chosen {
                    candidate = chosen
                } else {
                    // No torrent: YouTube's file, unless a direct source plays it (it comes first).
                    // Remembered only when the providers answered "none" (not when they timed out).
                    guard !Task.isCancelled, self.generation == g,
                          await DirectSources.stream(for: listed, in: nextRelease) == nil else { return }
                    let none = await self.resolver.foundNothing(for: nextRelease.id)
                    await self.prepareYouTube(next, at: n, after: i, generation: g, remember: none)
                    return
                }
                guard !Task.isCancelled, self.generation == g, self.queue.indices.contains(n), self.queue[n].id == next.id else { return }
                // Picked for the release: the track loads straight from this torrent when it comes up
                // (or behind its YouTube backup, the prepared stream reused).
                self.chosenTorrent[nextRelease.id] = candidate
                let wanted = TrackFileMatcher.Wanted(listed, release: nextRelease.title)
                let matcher = TrackFileMatcher(wanted: wanted, discCount: nextRelease.discCount ?? 1)
                self.setUpcoming(n, next) { $0.torrent = (nextRelease, candidate, matcher, listed) }
                let link = await StreamCache.startLink(for: candidate)
                guard !Task.isCancelled, self.generation == g else { return }
                self.session.prepare(magnet: link, infoHash: candidate.infoHash, matcher: matcher)
            } catch SourceError.noRelease {
                // The catalog cannot map it: YouTube plays it when it comes up (no torrent search).
                guard !Task.isCancelled, self.generation == g else { return }
                await self.prepareYouTube(next, at: n, after: i, generation: g, remember: true)
            } catch {
                // Nothing prepared but its backup: the track starts from scratch when it comes up.
            }
        }
    }

    /// The prepared torrent no longer has a track to come: stopped. Kept while this
    /// track's torrent is still searched behind YouTube (it may be that one, prepared earlier).
    private func dropPrepared(holdTorrent: Bool) {
        cancelBackup()
        guard !holdTorrent else { return }
        session.cancelPrepared(keeping: (behind?.found?.candidate.infoHash))
    }

    /// Applies `change` to the upcoming entry of the track at `n`, created if needed.
    private func setUpcoming(_ n: Int, _ track: Track, _ change: (inout Upcoming) -> Void) {
        var entry = upcoming.flatMap { $0.index == n && $0.track.id == track.id ? $0 : nil } ?? Upcoming(index: n, track: track)
        change(&entry)
        upcoming = entry
    }

    /// The next track's YouTube file as a backup of its torrent, built once per track.
    private func prepareBackup(_ next: Track, at n: Int, after i: Int) {
        guard youtubeMayPlay(next) else { return }
        if let up = upcoming, up.index == n, up.track.id == next.id, up.youtube != nil { return }
        if let b = backupFor, b.index == n, b.trackId == next.id { return }
        backupTask?.cancel()
        backupFor = (n, next.id)
        let g = generation
        // Timed in the log: whether it overlaps a transition.
        let began = ProcessInfo.processInfo.systemUptime
        log.info("Backup of \(next.title, privacy: .public) started at uptime \(String(format: "%.1f", began), privacy: .public) s")
        backupTask = Task { [weak self] in
            await self?.prepareYouTube(next, at: n, after: i, generation: g, remember: false, backup: true)
            let ended = ProcessInfo.processInfo.systemUptime
            log.info("Backup of \(next.title, privacy: .public) done at uptime \(String(format: "%.1f", ended), privacy: .public) s (\(String(format: "%.1f", ended - began), privacy: .public) s)")
            // Done (in `upcoming`, or failed): asked again, it starts anew (from the cache once built).
            guard let self, !Task.isCancelled, self.backupFor?.index == n, self.backupFor?.trackId == next.id else { return }
            self.backupTask = nil
            self.backupFor = nil
        }
    }

    private func cancelBackup() {
        backupTask?.cancel()
        backupTask = nil
        backupFor = nil
    }

    /// Whether the next track's YouTube backup may download now (`NextSource.backupMayDownload`).
    private var backupMayDownload: Bool {
        NextSource.backupMayDownload(streamingTorrent: isTorrent, currentFileComplete: session.currentFileComplete,
                                     remaining: duration > 0 ? max(0, duration - elapsed) : nil,
                                     crossfade: crossfade, mode: transitionMode)
    }

    /// Prepares the next track's YouTube file: built while this one plays, then queued
    /// or crossfaded in from it. `remember`: found by a fresh search without a torrent,
    /// recorded once it plays. `backup`: a backup of its torrent.
    private func prepareYouTube(_ next: Track, at n: Int, after i: Int, generation g: Int, remember: Bool, backup: Bool = false) async {
        guard youtubeMayPlay(next), let stream = await YouTubeSource.shared.stream(for: next),
              !Task.isCancelled, generation == g, mayBuildFile(of: stream.videoId) else { return }
        // A backup: not while the torrent playing still downloads its file (it needs the bandwidth), until near the end.
        while backup, !Task.isCancelled, generation == g, !backupMayDownload {
            try? await Task.sleep(for: .seconds(2))
        }
        guard !Task.isCancelled, generation == g else { return }
        do {
            let file = try await YouTubeAudioFiles.shared.file(for: stream, track: next)
            guard !Task.isCancelled, generation == g, index == i, queue.indices.contains(n), queue[n].id == next.id else { return }
            log.info("YouTube file of \(stream.videoId, privacy: .public) ready for the next track\(backup ? " (backup)" : "", privacy: .public)")
            setUpcoming(n, next) { entry in
                // A file found without a torrent stays so, whichever call ends last.
                let wasBackup = entry.youtube?.backup ?? true
                entry.youtube = (file, stream.videoId, stream.title, stream.codecLabel,
                                 remember ? stream : entry.youtube?.stream, backup && wasBackup)
            }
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
        let tracks = indices.map { queue[$0] }.filter { DownloadManager.shared.localTrack(id: $0.id) == nil && !$0.isFromSite }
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

    /// The track's range when it is part of a disc image: from its CUE sheet
    /// (`fromSheet`), else estimated from the catalog's durations of the tracks
    /// before it. nil for a track in its own file.
    private func clipRange(for track: Track, matcher: TrackFileMatcher, release: Release) async
        -> (clip: (start: TimeInterval, end: TimeInterval?), fromSheet: Bool)? {
        guard case .image(_, let cueIndex)? = session.location(of: matcher) else { return nil }
        let sheet = await session.cueSheet(at: cueIndex)
        let range = TrackRange.inImageWithSource(wanted: matcher.wanted, sheet: sheet, releaseTracks: release.tracks)
        return ((range.start, range.end), range.fromSheet)
    }

    private func startPlayback(_ url: URL, track: Track, range: (start: TimeInterval, end: TimeInterval?)? = nil) {
        clipStart = range?.start ?? 0
        clipEnd = range?.end
        if let end = clipEnd { duration = end - clipStart }
        playing = (url, track)
        // Set again by the torrent paths, after this.
        streamedFile = nil
        // Another source plays it: YouTube's file is not needed.
        if sourceName != YouTubeSource.sourceName { cancelYouTubeFileBuild() }
        unavailable.remove(track.id)
        failedInQueue.remove(track.id)
        let restored = restoredPlay?.trackId == track.id ? restoredPlay : nil
        restoredPlay = nil
        if restored?.counted == true {
            // Restored after a relaunch, in the history already: only the time heard from here counts.
            ScrobbleCenter.shared.trackStarted(self.current ?? track)
            StatsStore.shared.trackStarted(self.current ?? track)
        } else if resumeAt?.trackId != track.id || restored != nil {
            // Not when resumed from another source (lighter, YouTube): the same play, already counted.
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
        tempoMap = nil
        // Stalled in a mix: the outgoing track plays on without it.
        dj.leaveBridge(usable: false)
        let item = makeItem(url, trimDB: trimDB)
        if let end = clipEnd { item.forwardPlaybackEndTime = CMTime(seconds: end, preferredTimescale: 600) }
        observe(item)
        player.replaceCurrentItem(with: item)
        dj.opened(item, atStart: clipStart + offset <= 0)
        dj.release()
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
                    // A DJ item before its drop: its length is not the track's shown.
                    if self.tempoMap?.item === item, self.tempoMap?.map.isLeaving == true { return }
                    let seconds = self.fileSeconds(seconds, of: item)
                    if self.rejectOtherRecording(itemSeconds: seconds) { return }
                    self.duration = (self.clipEnd.map { min($0, seconds) } ?? seconds) - self.clipStart
                    self.updateNowPlaying()
                }
            }
        }
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.itemEnded() }
        }
        if let stalledObserver { NotificationCenter.default.removeObserver(stalledObserver) }
        stalledObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemPlaybackStalled, object: item, queue: .main) { [weak self, weak item] _ in
            MainActor.assumeIsolated {
                guard let self, let item else { return }
                let seconds = item.currentTime().seconds
                log.error("Playback stalled at \(seconds, privacy: .public) s (file \(self.fileSeconds(seconds, of: item), privacy: .public) s)\(self.fadeTimer != nil ? " during a fade" : "", privacy: .public)")
            }
        }
    }

    /// The file's time at `seconds` of `item`: an AutoMix or DJ item has its
    /// own (`ItemTimeMap`), the same otherwise.
    private func fileSeconds(_ seconds: Double, of item: AVPlayerItem?) -> Double {
        guard let map = tempoMap, let item, map.item === item, seconds.isFinite else { return seconds }
        return map.map.fileTime(forItem: seconds)
    }

    /// The current item's position in its file (before `clipStart` is taken off).
    private var currentFileSeconds: Double {
        fileSeconds(player.currentTime().seconds, of: player.currentItem)
    }

    /// The current item's time at `seconds` of its file (a slowed AutoMix item runs behind it after its glide).
    private func itemSeconds(_ seconds: Double) -> Double {
        guard let map = tempoMap, map.item === player.currentItem else { return seconds }
        return map.map.itemTime(forFile: seconds)
    }

    /// The current item's length in its file's seconds (a slowed AutoMix item lasts longer than its file).
    private var currentFileLength: Double? {
        guard let item = player.currentItem else { return nil }
        // Two tracks in it: its length says nothing of the one shown.
        if let map = tempoMap, map.item === item, map.map.isLeaving { return duration > 0 ? duration : nil }
        let seconds = fileSeconds(item.duration.seconds, of: item)
        return seconds.isFinite && seconds > 0 ? seconds : nil
    }

    /// An AutoMix item still in its tempo curve, off its file's tempo, or a DJ
    /// item not on the incoming track alone yet. Not `fadeTimer`: a pause ends
    /// the mix (`finishFade`), the curve plays on.
    private var inTempoCurve: Bool {
        guard let map = tempoMap, map.item === player.currentItem, let end = map.map.settles else { return false }
        return currentFileSeconds < end
    }

    /// The file an item plays: its URL, or its source's for an AutoMix composition.
    private static func fileURL(of item: AVPlayerItem?) -> URL? {
        (item?.asset as? AVURLAsset)?.url
            ?? (item?.asset as? AVComposition)?.tracks.first?.segments.first { !$0.isEmpty }?.sourceURL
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

    /// The current track's item has ended (AVPlayer's end notification, or `watchEnd`):
    /// the queued item, if any, is moved to and adopted; else the next track loads.
    private func itemEnded() {
        // Never seen: a DJ item's drop comes long before its end.
        dj.reachDrop()
        if let queued = queuedItem, let upcoming {
            // AVQueuePlayer posts the end before it moves on to the queued item (still the
            // ended one as current): moved on now, else it would be loaded afresh.
            if player.currentItem !== queued, player.items().contains(queued) { player.advanceToNextItem() }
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
        itemEnded()
    }

    // MARK: Transitions

    /// Queues the next track (gapless) or starts its crossfade, once its file
    /// is complete on disk: a download's, its torrent's, else its YouTube file
    /// (`NextSource`). Not for CUE tracks (ranges of one image).
    private func watchTransition() {
        // `fadeTimer`, `inTempoCurve`: an AutoMix still gliding to its tempo after the overlap.
        guard phase == .playing, playing != nil, clipStart == 0, clipEnd == nil, fadingOut == nil, pendingMix == nil,
              fadeTimer == nil, !inTempoCurve, !sleepAtTrackEnd, let i = index, let upcoming,
              upcoming.index == QueueOrder.next(after: i, count: queue.count, repeat: repeatMode),
              upcoming.index != i, queue.indices.contains(upcoming.index),
              queue[upcoming.index].id == upcoming.track.id else { return }
        // A DJ set ends on its own ending: the next track follows it gapless, without crossfade nor AutoMix.
        let fromSet = playing?.track.isDJSet == true
        let crossfade = fromSet ? 0 : self.crossfade
        let mode = fromSet ? .fade : transitionMode
        let alreadyHandled = queuedItem != nil
        // In seconds of real time: the fade runs on the wall clock.
        let remaining = duration > 0 ? max(0, duration - elapsed) : nil
        var url: URL?
        if !alreadyHandled {
            if let committed = upcoming.committed {
                url = committed
            } else {
                let torrentFile = upcoming.torrent.flatMap { session.localFileURL(for: $0.matcher, infoHash: $0.candidate.infoHash) }
                // A range of a disc image: loaded from its torrent at the end, as without a backup.
                let inImage = upcoming.torrent.map { session.isInImage($0.matcher, infoHash: $0.candidate.infoHash) } ?? false
                // A torrent is coming: prepared, searched, or held while this track's is searched behind YouTube.
                let planned = upcoming.torrent != nil
                    || (nextTorrentSearch?.index == upcoming.index && nextTorrentSearch?.trackId == upcoming.track.id)
                    || (behind.map { $0.generation == generation && $0.found == nil } ?? false)
                let pick = NextSource.pick(offline: upcoming.offlineURL != nil, torrentPlanned: planned, torrentInImage: inImage,
                                           torrentReady: torrentFile != nil, youtubeReady: upcoming.youtube != nil,
                                           remaining: remaining, crossfade: crossfade, mode: mode)
                switch pick {
                case .offline: url = upcoming.offlineURL
                case .torrent: url = torrentFile
                case .youtube: url = upcoming.youtube?.file
                case .wait: url = nil
                }
                // Kept: AutoMix analyses that file, and a torrent completing later does not replace it.
                if let url {
                    self.upcoming?.committed = url
                    let source = pick == .youtube && upcoming.youtube?.backup == true ? "youtube backup" : "\(pick)"
                    log.info("Next track \(upcoming.track.title, privacy: .public) committed to \(source, privacy: .public), \(remaining.map { "\(Int($0)) s" } ?? "?", privacy: .public) left")
                }
            }
        }
        // AutoMix DJ first, its answer known before AutoMix's own window opens.
        if mode == .dj, let url, !alreadyHandled, let remaining, watchDJ(to: upcoming, url: url, remaining: remaining) { return }
        if mode.beatmatches, let url, !alreadyHandled, url.isFileURL, let current = playing {
            if let file = analysableFile() {
                if watchAutoMix(from: (file, current.track), to: upcoming, url: url) { return }
            } else if let remaining, remaining > 15 {
                // Streamed, its file may complete meanwhile: not queued gapless
                // yet, which would leave AutoMix out.
                return
            }
        }
        switch TransitionPolicy.plan(crossfade: crossfade, remaining: remaining, duration: duration,
                                     nextReady: url != nil, alreadyHandled: alreadyHandled) {
        case .wait:
            break
        case .enqueue:
            guard let url else { return }
            let item = makeItem(url, glide: TapGlide(decibels: trimDB, from: 0), queued: true)
            player.insert(item, after: player.currentItem)
            queuedItem = item
        case .crossfade(let seconds):
            guard let url else { return }
            startCrossfade(to: upcoming, url: url, over: seconds)
        }
    }

    /// AutoMix DJ's part of the transition watch. False: AutoMix's turn.
    private func watchDJ(to upcoming: Upcoming, url: URL, remaining: TimeInterval) -> Bool {
        guard let current = playing else { return false }
        let now = currentFileSeconds
        guard now.isFinite else { return true }
        // Streamed at first: its complete file once there, the same samples (checked before the hand-over).
        let file = analysableFile() ?? current.url
        let pair = DJTransition.Pair(outgoingId: current.track.id, outgoingFile: file, incomingId: upcoming.track.id, incomingFile: url)
        if youtubeHLS != nil {
            dj.refuse(pair, "no audio tap on YouTube's stream")
            return false
        }
        if let reason = DJSchedule.refusal(outgoing: current.track, outgoingFile: file, outgoingDuration: duration,
                                           incoming: upcoming.track, incomingFile: url) {
            dj.refuse(pair, reason)
            return false
        }
        djNext = upcoming
        djNext?.committed = url
        return dj.watch(pair, now: now, remaining: remaining, entered: enteredAt, trimDB: trimDB)
    }

    /// Back to the outgoing track in the middle of its DJ mix, from its own file.
    private func returnToOutgoing(at seconds: TimeInterval) {
        log.info("DJ mix left at \(self.elapsed, privacy: .public) s for \(seconds, privacy: .public) s of the outgoing track")
        dj.leaveBridge(usable: true)
        player.automaticallyWaitsToMinimizeStalling = true
        openItem(at: seconds)
        elapsed = seconds
        updateNowPlaying()
    }

    /// The queue changed during a DJ mix: the track being mixed in stays the
    /// next one, before any put in front of it. False: it no longer comes.
    private func keepDJNext() -> Bool {
        guard var next = djNext, let i = index, !sleepAtTrackEnd, repeatMode != .one else { return false }
        let id = next.track.id
        if let n = QueueOrder.next(after: i, count: queue.count, repeat: repeatMode), n != i, queue[n].id == id {
            next.index = n
        } else if let j = queue.indices.first(where: { $0 > i && queue[$0].id == id }),
                  let moved = QueueEdit.move(queue, from: IndexSet(integer: j), to: i + 1, current: i) {
            queue = moved
            next.index = i + 1
        } else if repeatMode == .all, let j = queue.indices.first(where: { $0 < i && queue[$0].id == id }) {
            next.index = j
        } else {
            return false
        }
        djNext = next
        return true
    }

    /// The current track's complete file, for AutoMix to analyse: the file
    /// playing, else, streamed, its torrent's file once complete or YouTube's
    /// file once built. nil until then: the usual transition.
    private func analysableFile() -> URL? {
        guard let current = playing else { return nil }
        if current.url.isFileURL { return current.url }
        if let streamed = streamedFile, streamed.trackId == current.track.id {
            return session.localFileURL(for: streamed.matcher, infoHash: streamed.infoHash)
        }
        if let stream = youtubeHLS { return YouTubeAudioFiles.shared.cachedFile(videoId: stream.videoId) }
        return nil
    }

    /// AutoMix's part of the transition watch: analyses both files once, then
    /// starts the mix a few seconds before its exit. False: no plan, the
    /// usual crossfade or gapless follows.
    private func watchAutoMix(from current: (url: URL, track: Track), to upcoming: Upcoming, url: URL) -> Bool {
        // With the incoming file: a plan kept over a refresh (`refreshUpcoming`)
        // is not used for another file of the same track (its beats differ).
        let key = "\(current.track.id)>\(upcoming.track.id)>\(url.path)"
        guard let autoMix, autoMix.key == key else {
            if autoMixTask == nil || self.autoMix?.key != key {
                self.autoMix = (key, nil)
                autoMixTask?.cancel()
                let outgoing = current.url
                let ids = (outgoing: current.track.id, incoming: upcoming.track.id)
                // The plan must be ready before its exit: none before the
                // time it takes, and a margin to prepare the incoming track.
                let startedAt = currentFileSeconds
                autoMixTask = Task { [weak self] in
                    let plan = await Task.detached(priority: .utility) { () -> AutoMixPlan? in
                        let clock = ContinuousClock.now
                        // Two minutes each side: a techno intro or outro runs 32 bars or more.
                        guard let out = AudioAnalyzer.analyze(file: outgoing, from: -120, seconds: 120),
                              let inc = AudioAnalyzer.analyze(file: url, from: 0, seconds: 120) else {
                            log.error("AutoMix: a file could not be analysed")
                            return nil
                        }
                        // Their middles (not their outros), to check each tempo holds through the track.
                        let outMiddle = AudioAnalyzer.analyze(file: outgoing, from: out.duration / 2 - 15, seconds: 30)?.analysis
                        let incMiddle = AudioAnalyzer.analyze(file: url, from: inc.duration / 2 - 15, seconds: 30)?.analysis
                        // Kept for « Enchaîner » and the mixes: what each track's middle sounds like.
                        let sounds = [(ids.outgoing, outMiddle), (ids.incoming, incMiddle)]
                            .compactMap { id, middle in middle.flatMap(TrackSound.measure).map { (id, $0) } }
                        if !sounds.isEmpty {
                            Task { @MainActor in for (id, sound) in sounds { TempoStore.shared.record(sound, for: id) } }
                        }
                        let keys = [(ids.outgoing, TrackKey([out.analysis, outMiddle].compactMap { $0 })), (ids.incoming, TrackKey([inc.analysis, incMiddle].compactMap { $0 }))]
                            .compactMap { id, key in key.map { (id, $0) } }
                        Task { @MainActor in for (id, key) in keys { TempoStore.shared.record(key, for: id) } }
                        // Why it is (or is not) beatmatched.
                        log.info("AutoMix analysis: \(AutoMixPlanner.explain(outgoing: out.analysis, incoming: inc.analysis, outgoingMiddle: outMiddle, incomingMiddle: incMiddle), privacy: .public)")
                        let took = Double((ContinuousClock.now - clock).components.seconds) + 1
                        let earliest = startedAt.isFinite ? startedAt + took + 6 : 0
                        return AutoMixPlanner.plan(outgoing: out.analysis, outgoingDuration: out.duration, incoming: inc.analysis,
                                                   outgoingMiddle: outMiddle, incomingMiddle: incMiddle, earliestExit: earliest)
                    }.value
                    guard let self, !Task.isCancelled, self.autoMix?.key == key else { return }
                    self.autoMix = (key, plan)
                    self.autoMixTask = nil
                    if let plan {
                        log.info("AutoMix \(String(describing: plan.style), privacy: .public): exit \(plan.exit, privacy: .public) s, entry \(plan.entry, privacy: .public) s, length \(plan.length, privacy: .public) s, rate \(plan.rate, privacy: .public), swap \(plan.bassSwap, privacy: .public)")
                    }
                }
                return true
            }
            return autoMixTask != nil
        }
        if autoMixTask != nil { return true }
        guard let plan = autoMix.plan else { return false }
        // The exit is in file time (this track may be an AutoMix item, the same after its glide).
        let now = currentFileSeconds
        guard now.isFinite else { return true }
        // Missed (a seek, a pause): the usual transition.
        if now > plan.exit + 0.5 { return false }
        if now >= plan.exit - 4 { prepareAutoMix(plan, to: upcoming, url: url) }
        return true
    }

    /// Prerolls the next track at its entry and starts it on the host clock
    /// when the outgoing one reaches the exit downbeat. Always at rate 1: a
    /// stretch is baked into the item (`makeAutoMixItem`).
    private func prepareAutoMix(_ plan: AutoMixPlan, to upcoming: Upcoming, url: URL) {
        let incoming = AVQueuePlayer()
        // Required by setRate(_:time:atHostTime:).
        incoming.automaticallyWaitsToMinimizeStalling = false
        let incomingBass = BassControl()
        incomingBass.gainDB = plan.mix(at: 0).incomingBassDB
        let curve = plan.tempoCurve
        // Item time: past the lead of a stretched item.
        let entrySeconds = curve.itemTime(forFile: plan.entry)
        // After AutoMix DJ: at the outgoing track's level through the overlap, its own after it.
        let glide = TapGlide(decibels: trimDB, from: entrySeconds + plan.length)
        // A blend or a fade (no stretch): the usual item, ready at once.
        let plain = curve.segments.isEmpty ? makeItem(url, bass: incomingBass, glide: glide) : nil
        plain?.audioTimePitchAlgorithm = .spectral
        incoming.volume = 0
        if let plain { incoming.insert(plain, after: nil) }
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                guard let item = incoming.currentItem else { self.finishFade(); return }
                self.startAutoMix(plan, curve: curve, incoming: incoming, item: item, url: url, bass: incomingBass, upcoming: upcoming)
            }
        }
        pendingMix = (incoming, work)
        let entry = CMTime(seconds: entrySeconds, preferredTimescale: 44100)
        Task { [weak self] in
            let item: AVPlayerItem
            if let plain {
                item = plain
            } else {
                do {
                    item = try await Self.makeAutoMixItem(url, curve: curve, bass: incomingBass, glide: glide)
                } catch {
                    log.error("AutoMix composition failed: \(error.localizedDescription, privacy: .public)")
                    guard let self, self.pendingMix?.player === incoming else { return }
                    // It would fail the same way at the next tick: the usual transition.
                    self.autoMix?.plan = nil
                    self.finishFade()
                    return
                }
                guard let self, self.pendingMix?.player === incoming else { return }
                incoming.insert(item, after: nil)
                log.info("AutoMix item: composition, lead \(String(format: "%.3f", curve.lead), privacy: .public) s, tail \(String(format: "%.3f", curve.tail), privacy: .public) s, \(curve.segments.count, privacy: .public) spans, glide end \(String(format: "%.2f", curve.end ?? 0), privacy: .public) s (file), start item \(String(format: "%.3f", entrySeconds), privacy: .public) s")
            }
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
                incoming.preroll(atRate: 1) { done.resume(returning: $0) }
            }
            guard self.pendingMix?.player === incoming else { return }
            // Both on the host clock: the incoming downbeat lands on the outgoing one.
            let hostNow = CMClockGetTime(CMClockGetHostTimeClock())
            let outTime = self.currentFileSeconds
            let rate = max(Double(self.player.rate), 0.5)
            let delay = (plan.exit - outTime) / rate
            if delay > 0.02 {
                incoming.setRate(1, time: entry,
                                 atHostTime: CMTimeAdd(hostNow, CMTime(seconds: delay, preferredTimescale: 1_000_000_000)))
            } else {
                // Late by a little: the incoming track starts as far in (item time runs on the wall clock).
                incoming.setRate(1, time: CMTime(seconds: entrySeconds - delay, preferredTimescale: 44100),
                                 atHostTime: hostNow)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + max(0, delay), execute: work)
        }
    }

    /// The incoming file with its tempo curve baked in: a composition of
    /// `curve.lead` empty seconds then the file, its overlap and glide spans
    /// scaled. The player stays at rate 1 (a rate change while it plays drops
    /// some 170 ms of audio, at each step of the glide); the pitch algorithm
    /// applies to scaled edits, so the pitch holds. Past the glide, item time
    /// is file time, plus `curve.tail` for a slow-down (no lead then).
    private static func makeAutoMixItem(_ url: URL, curve: TempoCurve, bass: BassControl, glide: TapGlide?) async throws -> AVPlayerItem {
        // Precise timing: the composition's edits land on the analysed beats.
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        guard let source = try await asset.loadTracks(withMediaType: .audio).first else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let duration = try await asset.load(.duration)
        let composition = AVMutableComposition()
        guard let track = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw CocoaError(.featureUnsupported)
        }
        // In samples, each boundary rounded once: the spans stay contiguous.
        let scale: CMTimeScale = 44100
        func time(_ seconds: Double) -> CMTime { CMTime(value: CMTimeValue((seconds * Double(scale)).rounded()), timescale: scale) }
        let lead = time(curve.lead)
        if lead > .zero { track.insertEmptyTimeRange(CMTimeRange(start: .zero, duration: lead)) }
        try track.insertTimeRange(CMTimeRange(start: .zero, duration: duration), of: source, at: lead)
        // From the last span back: the earlier ones keep their place.
        for s in curve.segments.reversed() {
            let start = time(curve.lead + s.fileStart)
            let range = CMTimeRange(start: start, end: time(curve.lead + s.fileStart + s.fileLength))
            track.scaleTimeRange(range, toDuration: time(s.itemLength))
        }
        let item = AVPlayerItem(asset: composition)
        item.audioTimePitchAlgorithm = .spectral
        // The tap goes on the composition's track; ReplayGain is read from the file.
        EqualizerTap.attach(to: item, url: url, box: EqualizerStore.shared.box, bass: bass, glide: glide)
        return item
    }

    /// The incoming track has started: it becomes the current one, and the
    /// overlap (volumes, bass swap) runs on the wall clock. Its tempo glide
    /// is in its item, which plays at rate 1 throughout.
    private func startAutoMix(_ plan: AutoMixPlan, curve: TempoCurve, incoming: AVQueuePlayer, item: AVPlayerItem, url: URL,
                              bass incomingBass: BassControl, upcoming: Upcoming) {
        guard pendingMix?.player === incoming else { return }
        // The queue moved under it: not the track at its index any more.
        guard queue.indices.contains(upcoming.index), queue[upcoming.index].id == upcoming.track.id else {
            log.error("AutoMix to \(upcoming.track.title, privacy: .public) dropped: the queue changed")
            finishFade()
            return
        }
        pendingMix = nil
        let outgoing = player
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = nil
        fadingOut = outgoing
        fadingBass = bass
        bass = incomingBass
        attach(incoming)
        incoming.automaticallyWaitsToMinimizeStalling = false
        // A composition has no URL of its own: the file's, for the source and the YouTube cache.
        adopt(upcoming, item: item, url: url, map: curve.segments.isEmpty ? nil : .curve(curve))
        // adopt() reports 0:00: Now Playing gets the file's position (the entry, past a skipped intro).
        tick(item.currentTime())
        enteredAt = elapsed
        updateNowPlaying()
        let expected = curve.itemTime(forFile: plan.entry)
        let started = item.currentTime().seconds
        log.info("AutoMix started: incoming item \(String(format: "%.3f", started), privacy: .public) s (expected \(String(format: "%.3f", expected), privacy: .public)), drift \(Int(((started - expected) * 1000).rounded()), privacy: .public) ms")
        // Started late (prepareAutoMix's late path): the item is already that far
        // past its entry, and its tempo glide with it. The envelope starts as far
        // in, so volumes, bass swap and glide stay on one timeline.
        let late = started.isFinite && started - expected > 0.05 ? started - expected : 0
        let start = ProcessInfo.processInfo.systemUptime - late
        fadeTimer?.invalidate()
        fadeTimer = Self.timer(every: 0.03) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                let t = ProcessInfo.processInfo.systemUptime - start
                let mix = plan.mix(at: t / plan.length)
                self.fadingOut?.volume = mix.outgoing * self.outputGain
                self.fadingBass?.gainDB = mix.outgoingBassDB
                self.fadingBass?.highPassHz = mix.outgoingHighPassHz
                self.player.volume = mix.incoming * self.outputGain
                self.bass.gainDB = mix.incomingBassDB
                if t >= plan.length, let fadingOut = self.fadingOut {
                    fadingOut.pause()
                    fadingOut.removeAllItems()
                    self.fadingOut = nil
                    self.fadingBass = nil
                    let now = item.currentTime().seconds
                    log.info("AutoMix overlap done: item \(String(format: "%.3f", now), privacy: .public) s, file \(String(format: "%.3f", self.fileSeconds(now, of: item)), privacy: .public) s")
                }
                if t >= plan.length + plan.recovery {
                    let now = item.currentTime().seconds
                    log.info("AutoMix glide done: item \(String(format: "%.3f", now), privacy: .public) s, file \(String(format: "%.3f", self.fileSeconds(now, of: item)), privacy: .public) s, rate \(self.player.rate, privacy: .public)")
                    self.finishFade()
                    // Now Playing extrapolates at rate 1: set again from the file's time.
                    if self.player.currentItem === item {
                        self.tick(self.player.currentTime())
                        self.updateNowPlaying()
                    }
                }
            }
        }
    }

    private func startCrossfade(to upcoming: Upcoming, url: URL, over seconds: TimeInterval) {
        let incoming = AVQueuePlayer()
        let item = makeItem(url, glide: TapGlide(decibels: trimDB, from: seconds))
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
        fadeTimer = Self.timer(every: 0.05) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                let progress = (ProcessInfo.processInfo.systemUptime - start) / seconds
                let gains = TransitionPolicy.gains(progress: progress)
                self.fadingOut?.volume = gains.outgoing * self.outputGain
                self.player.volume = gains.incoming * self.outputGain
                if progress >= 1 { self.finishFade() }
            }
        }
    }

    /// A repeating main-thread timer that keeps firing while the user scrolls
    /// or drags (a fade frozen then would leave the outgoing track to run
    /// out under the incoming one's quiet start).
    private static func timer(every interval: TimeInterval, _ block: @escaping @Sendable () -> Void) -> Timer {
        let timer = Timer(timeInterval: interval, repeats: true) { _ in block() }
        RunLoop.main.add(timer, forMode: .common)
        return timer
    }

    /// Ends a crossfade at once: the previous track stops, the new one at full volume.
    private func finishFade() {
        dj.disarm()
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
        bass.highPassHz = 0
        player.volume = outputGain
        if player.rate != 0, player.rate != 1 {
            // None expected: AutoMix bakes its tempo into the item (a rate change drops audio).
            log.info("Rate \(self.player.rate, privacy: .public) set back to 1")
            player.rate = 1
        }
        player.automaticallyWaitsToMinimizeStalling = true
        switchingSource = false
        // The file faded out may be pruned now.
        syncYouTubeFilesInUse()
    }

    /// Forgets the queued next item and any crossfade (a new track is loaded).
    private func clearTransition() {
        finishFade()
        dj.cancel()
        dj.release()
        djNext = nil
        autoMixTask?.cancel()
        autoMixTask = nil
        autoMix = nil
        queuedItem = nil
        upcoming = nil
        cancelBackup()
    }

    /// The next track has started from its file (gapless or crossfade): it
    /// becomes the current one, and the engine follows (switch, promotion),
    /// so the track after it gets prepared. Which source it is goes by the
    /// file queued, not by what was prepared.
    private func adopt(_ upcoming: Upcoming, item: AVPlayerItem, url: URL? = nil, map: ItemTimeMap? = nil) {
        let i = upcoming.index
        let url = url ?? Self.fileURL(of: item)
        // A stretched AutoMix item's tempo curve, or a DJ item's two tracks.
        tempoMap = map.map { (item, $0) }
        dj.cancel()
        if case .entered = map {} else { dj.release() }
        djNext = nil
        trimDB = 0
        enteredAt = 0
        queuedItem = nil
        self.upcoming = nil
        index = i
        elapsed = 0
        clipStart = 0
        clipEnd = nil
        duration = upcoming.track.duration
        if let url { playing = (url, upcoming.track) }
        LibraryStore.shared.update { $0.recordPlay(self.current ?? upcoming.track) }
        ScrobbleCenter.shared.trackStarted(self.current ?? upcoming.track)
        StatsStore.shared.trackStarted(self.current ?? upcoming.track)
        stall.reset()
        fallback.reset()
        generation += 1
        cancelContenders()
        behind = nil
        torrentBehindProgress = nil
        race = SourceRace(mode: SourceSettings.shared.startMode)
        cancelYouTubeLookup()
        cancelYouTubeRefresh()
        cancelYouTubeFileBuild()
        setYouTube(nil)
        observe(item)
        // The file's own length (the catalog's may differ): its status is
        // already known, so the observer above will not report it.
        if item.status == .readyToPlay, item.duration.seconds.isFinite, item.duration.seconds > 0 {
            duration = fileSeconds(item.duration.seconds, of: item)
        }
        phase = .playing
        loadTask?.cancel()
        let adopted = upcoming.youtube.flatMap { url == $0.file ? ($0.backup ? "youtube backup" : "youtube") : nil }
            ?? (upcoming.torrent != nil && (upcoming.offlineURL == nil || url != upcoming.offlineURL) ? "torrent" : "offline")
        log.info("Adopted \(upcoming.track.title, privacy: .public) from \(adopted, privacy: .public)")
        let now = ProcessInfo.processInfo.systemUptime
        if let video = upcoming.youtube, url == video.file {
            // From its YouTube file: nothing to stream.
            _ = race.ready(.youtube, now: now)
            sourceName = YouTubeSource.sourceName
            setYouTube((video.title, video.codec))
            currentSource = nil
            streamStatus = .init()
            if video.backup {
                // Its torrent was not ready in time: searched or downloaded behind it, as after
                // a race (its prepared stream is promoted), or dropped (mode 3).
                if race.mode.keepsTorrent {
                    behind = BackgroundTorrent(generation: generation, trackId: upcoming.track.id)
                    let track = upcoming.track
                    loadTask = Task { [weak self] in await self?.streamTorrents(track, at: i) }
                } else {
                    session.cancel(deleteData: false)
                }
            } else if let stream = video.stream {
                YouTubeOnlyStore.shared.record(trackId: upcoming.track.id, stream: stream)
            }
            updateNowPlaying()
            // Its torrent's release, when known: the next track of that album prefetches in
            // the same swarm, without a backup of its own.
            prefetchNext(after: i, release: video.backup ? upcoming.torrent?.release : nil)
            return
        }
        guard let torrent = upcoming.torrent, upcoming.offlineURL == nil || url != upcoming.offlineURL else {
            // Downloaded: nothing to stream.
            _ = race.ready(.direct, now: now)
            sourceName = Self.offlineSourceName
            currentSource = nil
            streamStatus = .init()
            updateNowPlaying()
            prefetchNext(after: i, release: nil)
            return
        }
        _ = race.ready(.torrent, now: now)
        sourceName = torrent.candidate.name
        isTorrent = true
        chosenTorrent[torrent.release.id] = torrent.candidate
        rememberSource(trackId: upcoming.track.id, release: torrent.release,
                       listed: torrent.listed, candidate: torrent.candidate)
        YouTubeOnlyStore.shared.forget(trackId: upcoming.track.id)
        currentSource = (torrent.release, torrent.candidate)
        updateNowPlaying()
        let g = generation
        loadTask = Task { [weak self] in
            guard let self else { return }
            _ = try? await self.session.start(magnet: torrent.candidate.magnet, infoHash: torrent.candidate.infoHash,
                                              matcher: torrent.matcher) { [weak self] status in
                guard let self, self.generation == g else { return }
                self.streamStatus = status
            }
            guard !Task.isCancelled, self.generation == g else { return }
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
        // During a fade (waits off, StallPolicy blind): any pause or wait of the player, logged.
        controlObservation = player.observe(\.timeControlStatus) { [weak self] observed, _ in
            let status = observed.timeControlStatus.rawValue
            let reason = observed.reasonForWaitingToPlay?.rawValue ?? "-"
            let seconds = observed.currentTime().seconds
            let id = ObjectIdentifier(observed)
            Task { @MainActor in
                guard let self, self.fadeTimer != nil, ObjectIdentifier(self.player) == id else { return }
                log.info("Player status \(status, privacy: .public) (waiting: \(reason, privacy: .public)) at item \(String(format: "%.3f", seconds), privacy: .public) s during a fade")
            }
        }
    }

    private func watchStall() {
        if let deadline = sleepDeadline, Date() >= deadline {
            sleepDeadline = nil
            if phase == .playing { togglePlayPause() }
        }
        watchEnd()
        watchTransition()
        // YouTube playing, its torrent complete behind it: playback moves to it (mode 2).
        watchSwitch()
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
            // A torrent or a direct source: the rest of the track from YouTube, if it has it;
            // YouTube: from its torrent, if one is ready behind it.
            // SoundCloud: its torrent behind it first (the better one, and YouTube would stop it).
            let resumed = isSoundCloudStandIn && resumeFromTorrent(at: i)
            if !resumed, !resumeFromYouTube(at: i, failure: failure), !resumeFromTorrent(at: i) { giveUp(on: i, message: failure) }
        }
    }

    /// The track playing cannot go on: greyed, then the next one after a moment.
    private func giveUp(on i: Int, message: String) {
        playing = nil
        clearTransition()
        player.removeAllItems()
        markFailed(queue[i].id)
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

    /// The torrent `track` played from, remembered for next time, unless it is a lighter
    /// one taken for a slow swarm (`switchToLighterSource`): the track would stay in that
    /// quality for good. Then the better one stays remembered, or none (searched again).
    private func rememberSource(trackId: String, release: Release, listed: Track, candidate: TorrentCandidate) {
        guard bitrateCap[release.id] == nil else { return }
        PlayedSourcesStore.shared.record(trackId: trackId, release: release, listed: listed, candidate: candidate)
    }

    private func tooHeavy(_ candidate: TorrentCandidate, of release: Release) -> Bool {
        guard let cap = bitrateCap[release.id], let rate = QualityFallback.bitrate(of: candidate, release: release) else { return false }
        return rate > cap
    }

    /// An item for `url`, pitch kept when the speed changes, through the equalizer.
    /// `trimDB`: the level AutoMix DJ gave its track; `glide`: the one the track before leaves it.
    /// `queued`: it follows the current item in its player.
    private func makeItem(_ url: URL, bass: BassControl? = nil, trimDB: Float = 0, glide: TapGlide? = nil, queued: Bool = false) -> AVPlayerItem {
        if let stream = youtubeHLS, stream.url == url {
            // YouTube's HLS (its file could not be built): the signing client's headers on
            // every request. No equalizer (an HLS asset has no audio track to tap) and no
            // ReplayGain read (it would fetch the playlist, not a file's tags).
            return AVPlayerItem(asset: AVURLAsset(url: url, options: ["AVURLAssetHTTPHeaderFieldsKey": stream.headers]))
        }
        // An HLS stream (a long SoundCloud set): no audio track to tap, no tags to read.
        if url.pathExtension.lowercased() == "m3u8" { return AVPlayerItem(url: url) }
        // One opened before the mode changed plays on: `DJTransition` checks its clock.
        let item = url.isFileURL && transitionMode == .dj ? AVPlayerItem.local(url, queued: queued) : AVPlayerItem(url: url)
        EqualizerTap.attach(to: item, url: url, box: EqualizerStore.shared.box, bass: bass ?? self.bass, gain: pow(10, trimDB / 20), glide: glide)
        return item
    }

    /// Prepares the next track again after repeat, shuffle or the sleep timer
    /// changed which one follows: a queued item that no longer comes next is dropped.
    private func refreshUpcoming() {
        // In a DJ mix, nothing to prepare before its drop. Its track no longer
        // comes next (removed, repeat one, the sleep timer): the outgoing one plays on.
        if dj.isBridging {
            if keepDJNext() { return }
            returnToOutgoing(at: elapsed)
        }
        prepareTask?.cancel()
        lookaheadTask?.cancel()
        // The same track still comes next (repeat all mid-queue, a source setting,
        // the sleep timer cancelled): its analysed plan and a mix about to start
        // stay, or a late plan could no longer reach its exit.
        let sameNext = upcoming.map { up in
            guard !sleepAtTrackEnd, let i = index,
                  let n = QueueOrder.next(after: i, count: queue.count, repeat: repeatMode), n != i else { return false }
            return n == up.index && queue[n].id == up.track.id
        } ?? false
        if !sameNext {
            // An AutoMix planned or about to start for the track that no longer
            // comes next: dropped (it would start that one, at an index that has
            // moved). One under way (`fadeTimer`) or a source switch goes on.
            if pendingMix != nil, fadeTimer == nil, !switchingSource {
                log.info("AutoMix to \(self.upcoming?.track.title ?? "?", privacy: .public) dropped: the next track changed")
                finishFade()
            }
            dj.cancel()
            autoMixTask?.cancel()
            autoMixTask = nil
            autoMix = nil
        }
        if let queuedItem {
            log.info("Queued \(self.upcoming?.track.title ?? "?", privacy: .public) dropped: the next track is prepared again")
            player.remove(queuedItem)
            self.queuedItem = nil
        }
        upcoming = nil
        // A backup being built goes on if its track still comes next (prefetchNext cancels
        // it otherwise); one built already is taken again from the cache.
        guard let i = index, playing != nil else {
            cancelBackup()
            return
        }
        // While YouTube plays, the torrent behind it: the next track of its album prefetches from it.
        prefetchNext(after: i, release: currentSource?.release ?? behind?.found?.release)
    }

    /// The YouTube setting changed in Réglages › Sources: the next track is prepared
    /// again for it (its backup, its torrent). The start mode needs nothing: the track
    /// playing keeps its race's, the next load and adoption read the new one.
    func sourceSettingsChanged() {
        refreshUpcoming()
    }

    // MARK: Moving to the torrent (mode 2)

    /// Mode 2: YouTube plays and its torrent's file is complete: playback moves to it
    /// at the same position (`SourceSwitch`), when both versions are aligned.
    private func watchSwitch() {
        guard race.mode == .firstReadyThenSwitch, let b = behind, b.generation == generation, let found = b.found, !b.refused,
              let i = position(of: b.trackId, generation: b.generation),
              playsStandIn, playing?.track.id == b.trackId, b.attempts < 3, phase == .playing || phase == .paused,
              fadingOut == nil, pendingMix == nil, fadeTimer == nil, !dj.isArmed, !inTempoCurve, youtubeRefresh == nil,
              SourceSwitch.mayStart(elapsed: elapsed, duration: duration, crossfade: crossfade) else { return }
        // A track of an image: only with its CUE sheet's range (an estimated one would jump).
        if found.range != nil, !found.rangeFromSheet {
            log.info("Torrent of \(self.queue[i].title, privacy: .public): range estimated, stays on YouTube")
            behind?.refused = true
            return
        }
        guard let file = session.localFileURL(for: found.matcher, infoHash: found.candidate.infoHash,
                                              allowImage: found.range != nil) else { return }
        guard let length = b.length else {
            guard !b.measuring else { return }
            behind?.measuring = true
            let g = generation
            Task { [weak self] in
                let seconds = (try? await AVURLAsset(url: file).load(.duration))?.seconds
                guard let self, self.generation == g, self.behind != nil else { return }
                let whole = seconds.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
                if let range = found.range {
                    self.behind?.length = (range.end ?? whole).map { $0 - range.start }
                } else {
                    self.behind?.length = whole
                }
                if self.behind?.length == nil { self.behind?.refused = true }
                self.behind?.measuring = false
            }
            return
        }
        guard SourceSwitch.aligned(youtube: currentFileLength, torrent: length, track: queue[i].duration) else {
            log.info("Torrent of \(self.queue[i].title, privacy: .public) not aligned with YouTube (\(Int(length), privacy: .public) s): stays on YouTube")
            behind?.refused = true
            if SourceResolver.otherRecording(expected: queue[i].duration, actual: length) {
                Task { await self.discard(found.candidate, of: found.release) }
            }
            return
        }
        switchToTorrent(found, file: file, trackId: b.trackId)
    }

    /// The torrent's file prerolled at YouTube's position on a second player, started
    /// on the host clock (like AutoMix), then crossfaded in. Not an adoption: the same
    /// track, no play counted again.
    private func switchToTorrent(_ found: BackgroundTorrent.Found, file: URL, trackId: String) {
        let incoming = AVQueuePlayer()
        // Required by setRate(_:time:atHostTime:).
        incoming.automaticallyWaitsToMinimizeStalling = false
        // Through the equalizer, with its ReplayGain, like any file.
        // Its own filters, at rest as YouTube's are then: both play at once, and AutoMix DJ may be listening to YouTube's tap.
        let incomingBass = BassControl()
        let item = makeItem(file, bass: incomingBass, trimDB: trimDB)
        let start = found.range?.start ?? 0
        if let end = found.range?.end { item.forwardPlaybackEndTime = CMTime(seconds: end, preferredTimescale: 600) }
        incoming.volume = 0
        incoming.insert(item, after: nil)
        let g = generation
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.commitSwitch(found, incoming: incoming, item: item, bass: incomingBass, file: file, trackId: trackId, generation: g) }
        }
        // finishFade() tears it down (a pause, a seek, a skip).
        pendingMix = (incoming, work)
        switchingSource = true
        Task { [weak self] in
            for _ in 0..<60 where incoming.status != .readyToPlay || item.status != .readyToPlay {
                try? await Task.sleep(for: .milliseconds(50))
            }
            guard let self, self.pendingMix?.player === incoming, self.generation == g else { return }
            guard incoming.status == .readyToPlay, item.status == .readyToPlay else {
                // Tried again at the next tick, three times at most.
                self.behind?.attempts += 1
                self.finishFade()
                return
            }
            if self.phase == .paused {
                // Paused: in place, no fade.
                guard await incoming.seek(to: CMTime(seconds: start + self.elapsed, preferredTimescale: 44100),
                                          toleranceBefore: .zero, toleranceAfter: .zero),
                      self.pendingMix?.player === incoming else { return }
                work.perform()
                return
            }
            let target = self.currentFileSeconds - self.clipStart + SourceSwitch.lead
            guard target.isFinite,
                  await incoming.seek(to: CMTime(seconds: start + target, preferredTimescale: 44100),
                                      toleranceBefore: .zero, toleranceAfter: .zero),
                  self.pendingMix?.player === incoming else {
                if self.pendingMix?.player === incoming {
                    self.behind?.attempts += 1
                    self.finishFade()
                }
                return
            }
            _ = await withCheckedContinuation { (done: CheckedContinuation<Bool, Never>) in
                incoming.preroll(atRate: 1) { done.resume(returning: $0) }
            }
            guard self.pendingMix?.player === incoming, self.phase == .playing else {
                if self.pendingMix?.player === incoming { self.finishFade() }
                return
            }
            // Both on the host clock: the torrent's player picks up where YouTube's is then.
            let hostNow = CMClockGetTime(CMClockGetHostTimeClock())
            let now = self.currentFileSeconds - self.clipStart
            let delay = target - now
            if delay > 0.02 {
                incoming.setRate(1, time: CMTime(seconds: start + target, preferredTimescale: 44100),
                                 atHostTime: CMTimeAdd(hostNow, CMTime(seconds: delay, preferredTimescale: 1_000_000_000)))
            } else {
                incoming.setRate(1, time: CMTime(seconds: start + now, preferredTimescale: 44100), atHostTime: hostNow)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + max(0, delay), execute: work)
        }
    }

    /// The torrent's player has started at YouTube's position: it becomes the current
    /// one, YouTube fades out over `SourceSwitch.fade`.
    private func commitSwitch(_ found: BackgroundTorrent.Found, incoming: AVQueuePlayer, item: AVPlayerItem, bass incomingBass: BassControl,
                              file: URL, trackId: String, generation g: Int) {
        guard pendingMix?.player === incoming else { return }
        guard let i = position(of: trackId, generation: g), playsStandIn else {
            // Its player started already: stopped, YouTube plays on.
            finishFade()
            return
        }
        pendingMix = nil
        // Measured in watchSwitch: the torrent's length (its range's for a CUE track), not YouTube's.
        let length = behind?.length
        let outgoing = player
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = nil
        // The next track queued on YouTube's player: queued again on the torrent's (watchTransition).
        if let queuedItem {
            outgoing.remove(queuedItem)
            self.queuedItem = nil
        }
        upcoming?.committed = nil
        autoMixTask?.cancel()
        autoMixTask = nil
        autoMix = nil
        let paused = phase == .paused
        if paused {
            outgoing.pause()
            outgoing.removeAllItems()
            // Started on the host clock before a pause came (an interruption): held where YouTube stopped.
            incoming.pause()
            incoming.seek(to: CMTime(seconds: (found.range?.start ?? 0) + elapsed, preferredTimescale: 44100),
                          toleranceBefore: .zero, toleranceAfter: .zero)
        } else {
            fadingOut = outgoing
            fadingBass = bass
        }
        bass = incomingBass
        attach(incoming)
        incoming.automaticallyWaitsToMinimizeStalling = false
        // A plain item from the torrent's file: what AutoMix DJ had planned was from YouTube's.
        tempoMap = nil
        dj.cancel()
        dj.release()
        clipStart = found.range?.start ?? 0
        clipEnd = found.range?.end
        // Its item is ready already: observe(_:) sees no status change to read it from.
        if let length { duration = length }
        playing = (file, queue[i])
        observe(item)
        // After sourceName: its didSet clears isTorrent.
        sourceName = found.candidate.name
        isTorrent = true
        setYouTube(nil)
        currentSource = (found.release, found.candidate)
        streamStatus = behind?.lastStatus ?? .init()
        torrentBehindProgress = nil
        stall.reset()
        fallback.reset()
        cancelYouTubeRefresh()
        cancelYouTubeFileBuild()
        behind = nil
        log.info("Switched to the torrent \(found.candidate.name, privacy: .public) at \(Int(self.elapsed), privacy: .public) s")
        if paused {
            finishFade()
        } else {
            let begin = ProcessInfo.processInfo.systemUptime
            fadeTimer?.invalidate()
            fadeTimer = Self.timer(every: 0.05) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    let progress = (ProcessInfo.processInfo.systemUptime - begin) / SourceSwitch.fade
                    let gains = TransitionPolicy.gains(progress: progress)
                    self.fadingOut?.volume = gains.outgoing * self.outputGain
                    self.player.volume = gains.incoming * self.outputGain
                    if progress >= 1 { self.finishFade() }
                }
            }
        }
        updateNowPlaying()
        prefetchNext(after: i, release: found.release)
    }

    /// YouTube stopped for good mid-track and its torrent is ready behind it: the
    /// rest of the track from the torrent, from the same position.
    private func resumeFromTorrent(at i: Int) -> Bool {
        guard playsStandIn, let b = behind, position(of: b.trackId, generation: b.generation) == i, let found = b.found else { return false }
        log.info("\(self.isYouTube ? "YouTube" : "SoundCloud", privacy: .public) failed at \(Int(self.elapsed), privacy: .public) s: its torrent for the rest of \(self.queue[i].title, privacy: .public)")
        // Not aligned (an official video with an intro, a refused switch): YouTube's
        // position means nothing in it, the track starts over.
        // YouTube's video, when it is what played (not SoundCloud's version).
        let video = isYouTube ? youtubeLookup.flatMap { $0.trackId == b.trackId ? $0.found : nil } : nil
        let same = !b.refused && SourceSwitch.samePosition(youtube: currentFileLength ?? video?.duration,
                                                           officialVideo: video?.kind == .officialVideo, track: queue[i].duration)
        resumeAt = (queue[i].id, same ? elapsed : 0)
        playing = nil
        clearTransition()
        player.removeAllItems()
        stall.reset()
        fallback.reset()
        cancelYouTubeRefresh()
        sourceName = found.candidate.name
        isTorrent = true
        setYouTube(nil)
        currentSource = (found.release, found.candidate)
        streamStatus = b.lastStatus
        behind = nil
        torrentBehindProgress = nil
        let local = session.localFileURL(for: found.matcher, infoHash: found.candidate.infoHash, allowImage: found.range != nil)
        startPlayback(local ?? found.streamURL, track: queue[i], range: found.range)
        streamedFile = (queue[i].id, found.matcher, found.candidate.infoHash)
        prefetchNext(after: i, release: found.release)
        return true
    }

    private func tick(_ time: CMTime) {
        guard player.currentItem != nil, time.seconds.isFinite else { return }
        // Its boundary observer may miss the drop (a stall, the app suspended).
        if dj.isBridging, let bridge = dj.bridge, time.seconds >= bridge.drop { dj.reachDrop(); return }
        // In the file's time: lyrics, Now Playing and scrobbling follow the music, not the stretch.
        let position = max(0, fileSeconds(time.seconds, of: player.currentItem) - clipStart)
        // Heard time for scrobbling: small steps forward only, not seeks.
        let step = position - elapsed
        if phase == .playing, step > 0, step < 1.5 {
            ScrobbleCenter.shared.heard(step)
            StatsStore.shared.heard(step)
        }
        elapsed = position
        if dj.isBridging { updateShownRate() }
    }

    // MARK: System integration

    private func configureAudioSession() {
        #if os(iOS) || os(tvOS)
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default, policy: .longFormAudio)
        Self.activateSession()
        #endif
    }

    #if os(iOS) || os(tvOS)
    /// Activation blocks while the system sets the session up: off the main
    /// thread, then `then` on it.
    private static let sessionQueue = DispatchQueue(label: "Echo.audioSession", qos: .userInitiated)
    private static func activateSession(then: (@MainActor @Sendable () -> Void)? = nil) {
        sessionQueue.async {
            try? AVAudioSession.sharedInstance().setActive(true)
            if let then { DispatchQueue.main.async { MainActor.assumeIsolated { then() } } }
        }
    }
    #endif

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
                        // A second player waiting for its time would start during the call.
                        self.dj.settleHandOver()
                        self.finishFade()
                        self.player.pause()
                        self.phase = .paused
                        self.pausedByInterruption = true
                        self.updateNowPlaying()
                    }
                case .ended:
                    if self.pausedByInterruption, options.contains(.shouldResume) {
                        Self.activateSession { [weak self] in
                            guard let self, self.phase == .paused else { return }
                            self.togglePlayPause()
                        }
                    }
                    self.pausedByInterruption = false
                default:
                    break
                }
            }
        }
        outputDevices = AVAudioSession.sharedInstance().currentRoute.outputs.map(\.uid)
        center.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] note in
            let reason = (note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt).flatMap(AVAudioSession.RouteChangeReason.init)
            let devices = AVAudioSession.sharedInstance().currentRoute.outputs.map(\.uid)
            MainActor.assumeIsolated {
                guard let self else { return }
                // Another device (not a category change or a call on the
                // same one): Echo's own level was for the last one.
                if devices != self.outputDevices {
                    self.outputDevices = devices
                    self.outputGain = 1
                    self.volumeRefused = false
                }
                if reason == .oldDeviceUnavailable, self.phase == .playing { self.togglePlayPause() }
            }
        }
        #endif
    }

    private func configureRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated { if self?.phase == .paused { self?.togglePlayPauseFromRemote() } }
            return .success
        }
        center.pauseCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated { if self?.phase == .playing { self?.togglePlayPauseFromRemote() } }
            return .success
        }
        center.togglePlayPauseCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated { self?.togglePlayPauseFromRemote() }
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
        #if os(tvOS)
        // 15 s back / forward from the Siri Remote and the system's Now
        // Playing. Not on iOS, where they would take the place of previous /
        // next on the lock screen.
        center.skipBackwardCommand.preferredIntervals = [15]
        center.skipBackwardCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated { self?.skip(by: -15) }
            return .success
        }
        center.skipForwardCommand.preferredIntervals = [15]
        center.skipForwardCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated { self?.skip(by: 15) }
            return .success
        }
        #endif
    }

    #if os(tvOS)
    private func skip(by seconds: TimeInterval) {
        guard canSeek else { return }
        seek(to: min(max(elapsed + seconds, 0), duration))
    }
    #endif

    private func updateRemoteModes() {
        let center = MPRemoteCommandCenter.shared()
        switch repeatMode {
        case .off: center.changeRepeatModeCommand.currentRepeatType = .off
        case .all: center.changeRepeatModeCommand.currentRepeatType = .all
        case .one: center.changeRepeatModeCommand.currentRepeatType = .one
        }
        center.changeShuffleModeCommand.currentShuffleType = isShuffled ? .items : .off
    }

    /// The speed the lock screen runs the position at: in a DJ mix, the
    /// outgoing track's own, which stands still in its loops. Never 0, which
    /// would show it paused.
    private var shownRate: Double {
        guard let map = tempoMap, map.item === player.currentItem, map.map.isLeaving else { return 1 }
        return max(0.01, map.map.rate(atItem: player.currentTime().seconds))
    }

    /// Twice a second in a DJ mix: a loop begins or ends, a tempo changes.
    private func updateShownRate() {
        guard phase == .playing, var info = MPNowPlayingInfoCenter.default().nowPlayingInfo,
              let shown = info[MPNowPlayingInfoPropertyPlaybackRate] as? Double else { return }
        let rate = shownRate
        guard abs(rate - shown) > 0.02 else { return }
        info[MPNowPlayingInfoPropertyPlaybackRate] = rate
        info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = elapsed
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    private func updateNowPlaying() {
        #if os(iOS)
        WidgetBridge.update(track: current, isPlaying: phase == .playing)
        #endif
        #if os(macOS)
        updatePlaybackState()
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
            MPNowPlayingInfoPropertyPlaybackRate: phase == .playing ? shownRate : 0.0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: 1.0,
        ]
        ArtworkLoader.shared.nowPlayingArtwork(for: track.artworkURL) { artwork in
            guard self.current?.id == track.id, let artwork else { return }
            MPNowPlayingInfoCenter.default().nowPlayingInfo?[MPMediaItemPropertyArtwork] = artwork
        }
    }

    #if os(macOS)
    /// macOS goes by this state, not the rate, for the Now Playing app and the media keys.
    private func updatePlaybackState() {
        MPNowPlayingInfoCenter.default().playbackState = current == nil ? .stopped : (phase == .playing ? .playing : .paused)
    }
    #endif
}

// MARK: AutoMix DJ

extension PlayerController: DJTransitionDelegate {
    var djPlayer: AVQueuePlayer { player }
    var djBass: BassControl { bass }
    var djOutputGain: Float { outputGain }
    func djItemSeconds(forFile seconds: Double) -> Double { itemSeconds(seconds) }

    func djHandedOver(to incoming: AVQueuePlayer, item: AVPlayerItem, bass: BassControl, bridge: DJBridge) {
        let outgoing = player
        // Before `observe`: this item's length is not the length of the track shown.
        tempoMap = (item, .leaving(bridge))
        observe(item)
        self.bass = bass
        attach(incoming)
        incoming.automaticallyWaitsToMinimizeStalling = false
        incoming.volume = outputGain
        stall.reset()
        outgoing.pause()
        outgoing.removeAllItems()
    }

    func djDropped(_ bridge: DJBridge, item: AVPlayerItem) {
        guard keepDJNext(), let next = djNext, let url = next.committed else {
            // Not reached: `refreshUpcoming` leaves a mix whose track is gone.
            log.error("DJ mix without its next track")
            openItem(at: elapsed)
            return
        }
        let entry = bridge.drop + bridge.shift
        if let track = current { StatsStore.shared.mixedOut(track, seconds: duration - bridge.outgoingTime(atItem: bridge.drop)) }
        adopt(next, item: item, url: url, map: .entered(bridge))
        StatsStore.shared.mixedOut(current ?? next.track, seconds: entry)
        trimDB = bridge.trimDB
        enteredAt = entry
        player.automaticallyWaitsToMinimizeStalling = true
        // adopt() reports 0:00: Now Playing gets the drop's position.
        tick(item.currentTime())
        updateNowPlaying()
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
