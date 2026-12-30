import Foundation

/// How a track starts with YouTube on: its torrents and YouTube load at once,
/// the first ready plays; what then becomes of a torrent ready behind YouTube.
public enum SourceStartMode: String, CaseIterable, Sendable {
    /// The first ready plays; a torrent behind YouTube downloads on, cached for next time.
    case firstReadyKeepTorrent
    /// Same, then playback moves to the torrent once its file is complete (`SourceSwitch`).
    case firstReadyThenSwitch
    /// The first ready plays the whole track; the other stops.
    case firstReadyOnly

    public static let `default` = SourceStartMode.firstReadyKeepTorrent

    /// The mode stored in the settings; nil or unknown: the default.
    public init(stored: String?) { self = stored.flatMap(Self.init(rawValue:)) ?? .default }

    /// The torrents go on behind YouTube (modes 1 and 2).
    public var keepsTorrent: Bool { self != .firstReadyOnly }
}

/// One load's race between its torrents, YouTube and a direct source: who
/// plays, and what a torrent ready after YouTube does. Pure logic.
public struct SourceRace: Sendable, Equatable {
    public enum Source: Sendable, Equatable { case torrent, youtube, direct }

    public enum Claim: Sendable, Equatable {
        /// Nothing plays yet: this one starts.
        case play
        /// YouTube during a known torrent's head start: ask again after this long.
        case wait(TimeInterval)
        /// A torrent ready behind YouTube (mode 1): it downloads on, cached for next time.
        case keepInBackground
        /// A torrent ready behind YouTube (mode 2): playback moves to it once its file is complete.
        case switchWhenComplete
        /// Too late: mode 3, or another source already plays.
        case drop
    }

    /// A torrent on disk or prepared starts in about a second: YouTube waits this long for it.
    public static let knownTorrentHold: TimeInterval = 4
    /// SoundCloud found the track (AAC 160 kbit/s, better than YouTube's 128): YouTube
    /// waits this long for its file.
    public static let directHold: TimeInterval = 3

    public let mode: SourceStartMode
    public private(set) var winner: Source?
    public private(set) var torrentsFailed = false
    private var holdUntil: TimeInterval?
    private var directHoldUntil: TimeInterval?

    public init(mode: SourceStartMode = .default) { self.mode = mode }

    /// A torrent known to start fast (on disk, prepared): YouTube gives it a head start.
    public mutating func holdForKnownTorrent(now: TimeInterval) { holdUntil = now + Self.knownTorrentHold }

    /// The known torrent failed: YouTube no longer waits.
    public mutating func releaseHold() { holdUntil = nil }

    /// A direct source of better quality than YouTube is on its way: YouTube gives it a head start.
    public mutating func holdForDirect(now: TimeInterval) { directHoldUntil = now + Self.directHold }

    /// That direct source failed: YouTube no longer waits for it.
    public mutating func releaseDirectHold() { directHoldUntil = nil }

    /// Every torrent of the track failed or none was found.
    public mutating func torrentsEnded() {
        torrentsFailed = true
        holdUntil = nil
    }

    /// The torrents are still searched or raced (not played, not failed).
    public var torrentPending: Bool { !torrentsFailed && winner != .torrent }

    /// `source` is ready to play at `now` (a monotonic clock in seconds).
    public mutating func ready(_ source: Source, now: TimeInterval) -> Claim {
        guard let winner else {
            if source == .youtube, let until = [holdUntil, directHoldUntil].compactMap({ $0 }).max(), now < until {
                return .wait(until - now)
            }
            self.winner = source
            return .play
        }
        // A torrent ready behind YouTube or a direct source (SoundCloud) goes on as the mode says.
        guard winner != .torrent, source == .torrent else { return .drop }
        switch mode {
        case .firstReadyKeepTorrent: return .keepInBackground
        case .firstReadyThenSwitch: return .switchWhenComplete
        case .firstReadyOnly: return .drop
        }
    }
}

/// Mode 2: when playback may move from YouTube to the track's torrent file at
/// the same position without an audible jump. Pure logic.
public enum SourceSwitch {
    /// The equal-power crossfade between the two versions (`TransitionPolicy.gains`).
    public static let fade: TimeInterval = 1.5
    /// Most length difference between the YouTube and torrent versions: beyond,
    /// one has an offset (an intro, a longer outro) and the switch would jump.
    public static let maxDrift: TimeInterval = 1.5
    /// No switch this close to the end (the next track's transition is near).
    public static let minRemaining: TimeInterval = 20
    /// Head start given to the torrent's player to seek and preroll.
    public static let lead: TimeInterval = 0.3

    /// Both lengths known, within `maxDrift` of each other, and each within the
    /// catalog's tolerance of the track's (max(4 s, 3 %): an official video with
    /// an intro fails it). An unknown length: false.
    public static func aligned(youtube: TimeInterval?, torrent: TimeInterval?, track: TimeInterval) -> Bool {
        guard let y = youtube, let t = torrent, y > 0, t > 0, abs(y - t) <= maxDrift else { return false }
        guard track > 0 else { return true }
        let tolerance = max(4, 0.03 * track)
        return abs(y - track) <= tolerance && abs(t - track) <= tolerance
    }

    /// Whether a position in the YouTube version is the same in the track's file
    /// (resuming one from the other): its length within the catalog's tolerance
    /// of the track's (max(4 s, 3 %)). Unknown: true, unless an official video
    /// (often an intro or an outro of its own).
    public static func samePosition(youtube: TimeInterval?, officialVideo: Bool, track: TimeInterval) -> Bool {
        guard let y = youtube, y > 0, track > 0 else { return !officialVideo }
        return abs(y - track) <= max(4, 0.03 * track)
    }

    /// Whether a switch may start `elapsed` seconds into a track of `duration`:
    /// enough left for the fade before the next track's transition.
    public static func mayStart(elapsed: TimeInterval, duration: TimeInterval, crossfade: TimeInterval) -> Bool {
        duration > 0 && duration - elapsed >= max(minRemaining, crossfade + 10)
    }
}

/// Which file the next track starts from at the transition: a download, its
/// torrent's file once complete, or its YouTube file (alone, or as a backup of
/// a torrent not complete near the end). Pure logic.
public enum NextSource {
    public enum Pick: Equatable, Sendable { case wait, offline, torrent, youtube }

    /// A YouTube backup is taken this long before the end (plus the crossfade)
    /// when its torrent's file is not complete.
    public static let youtubeLead: TimeInterval = 20
    /// With AutoMix: its analysis reads the last two minutes of the outgoing
    /// track, where a techno outro's mix may start well before the end.
    public static let autoMixLead: TimeInterval = 110
    /// With AutoMix DJ: both files are analysed whole, then the transition is
    /// rendered, all before AutoMix's own window.
    public static let djLead: TimeInterval = 200

    private static func lead(crossfade: TimeInterval, mode: TransitionMode) -> TimeInterval {
        switch mode {
        case .fade: return max(0, crossfade) + youtubeLead
        case .automix: return autoMixLead
        case .dj: return djLead
        }
    }

    /// Time left for a backup's lookup and download, on top of the lead it is taken at.
    public static let backupBuildTime: TimeInterval = 60

    /// Whether the next track's YouTube backup may download now: not while the
    /// torrent playing still downloads its file (the bandwidth is its), until
    /// `backupBuildTime` before the backup may be taken. `remaining` unknown: waits.
    public static func backupMayDownload(streamingTorrent: Bool, currentFileComplete: Bool, remaining: TimeInterval?,
                                         crossfade: TimeInterval, mode: TransitionMode) -> Bool {
        guard streamingTorrent, !currentFileComplete else { return true }
        guard let remaining else { return false }
        return remaining <= lead(crossfade: crossfade, mode: mode) + backupBuildTime
    }

    /// `torrentPlanned`: the next track has a torrent prepared, or its search
    /// still runs. `torrentInImage`: that torrent holds it as a range of a disc
    /// image (CUE): no transition plays a range, the track loads from it once
    /// this one ends, its backup not taken. `remaining`: seconds left in the
    /// current track (nil: unknown).
    public static func pick(offline: Bool, torrentPlanned: Bool, torrentInImage: Bool = false, torrentReady: Bool,
                            youtubeReady: Bool, remaining: TimeInterval?, crossfade: TimeInterval, mode: TransitionMode) -> Pick {
        if offline { return .offline }
        if torrentInImage { return .wait }
        if torrentReady { return .torrent }
        guard youtubeReady else { return .wait }
        guard torrentPlanned else { return .youtube }
        guard let remaining else { return .wait }
        return remaining <= lead(crossfade: crossfade, mode: mode) ? .youtube : .wait
    }
}
