import Foundation

/// Direct HTTP sources tried when no torrent plays a track: Bandcamp, then
/// SoundCloud (when on), then hearthis.at. SoundCloud answers a placeholder
/// URL (`SoundCloudSource.placeholder`), and only for playback, never for a download.
public enum DirectSources {
    /// Where SoundCloud (AAC 160 kbit/s) is asked: after Bandcamp (MP3 128, one
    /// lookup for a whole album: the checks whether a track has a source), first
    /// (the track about to play: the better one), or not (it failed just before).
    public enum SoundCloudOrder: Sendable { case afterBandcamp, first, skip }

    public static func stream(for listed: Track, in release: Release, forDownload: Bool = false,
                              soundCloud: SoundCloudOrder = .afterBandcamp) async -> (url: URL, source: String)? {
        if !forDownload, soundCloud == .first, let id = await SoundCloudSource.shared.match(for: listed, in: release) {
            return (SoundCloudSource.placeholder(id: id), SoundCloudSource.sourceName)
        }
        if let url = await BandcampSource.shared.stream(for: listed, in: release) { return (url, BandcampSource.sourceName) }
        if !forDownload, soundCloud == .afterBandcamp, let id = await SoundCloudSource.shared.match(for: listed, in: release) {
            return (SoundCloudSource.placeholder(id: id), SoundCloudSource.sourceName)
        }
        if let url = await HearthisSource.shared.stream(for: listed, in: release) { return (url, HearthisSource.sourceName) }
        return nil
    }

    /// How many of the release's tracks they stream, and from which sources.
    public static func streamable(in release: Release) async -> (count: Int, sources: [String]) {
        var count = 0
        var sources: [String] = []
        for track in release.tracks {
            guard let hit = await stream(for: track, in: release) else { continue }
            count += 1
            if !sources.contains(hit.source) { sources.append(hit.source) }
        }
        return (count, sources)
    }
}

extension Track {
    /// A track found on a site rather than in the catalog (a hearthis or
    /// YouTube set, a SoundCloud song): played from that site only, without a
    /// release, a torrent, a search on YouTube nor a radio.
    public var isFromSite: Bool {
        DJSet.path(of: self) != nil || SoundCloudTrack.id(of: self) != nil || YouTubeSet.videoId(of: self) != nil
    }

    /// A DJ set (hearthis, YouTube): hours of other artists' music under a
    /// channel's name (« Boiler Room »). Says nothing of the listener's taste:
    /// kept out of the mixes and the scrobbles, and never crossfaded out of.
    public var isDJSet: Bool {
        DJSet.path(of: self) != nil || YouTubeSet.videoId(of: self) != nil
    }
}
