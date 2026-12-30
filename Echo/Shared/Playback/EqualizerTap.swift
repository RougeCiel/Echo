import AVFoundation
import MediaToolbox
import EchoKit
import Observation
import os

/// The equalizer's settings for the UI, saved, and handed to the audio taps.
@MainActor
@Observable
final class EqualizerStore {
    static let shared = EqualizerStore()
    private static let key = "equalizer.settings"

    var settings: EqualizerSettings {
        didSet {
            guard settings != oldValue else { return }
            box.update(settings, effects)
            if let data = try? JSONEncoder().encode(settings) { UserDefaults.standard.set(data, forKey: Self.key) }
        }
    }

    /// ReplayGain, mono, crossfeed.
    var effects: AudioEffects {
        didSet {
            guard effects != oldValue else { return }
            box.update(settings, effects)
            if let data = try? JSONEncoder().encode(effects) { UserDefaults.standard.set(data, forKey: Self.effectsKey) }
        }
    }
    private static let effectsKey = "audio.effects"

    /// Read by the render threads.
    @ObservationIgnored let box: EqualizerBox

    private init() {
        let saved = UserDefaults.standard.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(EqualizerSettings.self, from: $0) }
        let initial = saved ?? EqualizerSettings()
        let savedEffects = UserDefaults.standard.data(forKey: Self.effectsKey).flatMap { try? JSONDecoder().decode(AudioEffects.self, from: $0) }
        let initialEffects = savedEffects ?? AudioEffects()
        settings = initial
        effects = initialEffects
        box = EqualizerBox(initial, initialEffects)
    }
}

/// The current settings with a version number, shared between the main
/// thread and the taps' render threads.
final class EqualizerBox: @unchecked Sendable {
    typealias State = (version: Int, settings: EqualizerSettings, effects: AudioEffects)
    private let state: OSAllocatedUnfairLock<State>

    init(_ settings: EqualizerSettings, _ effects: AudioEffects) { state = OSAllocatedUnfairLock(initialState: (0, settings, effects)) }

    func update(_ settings: EqualizerSettings, _ effects: AudioEffects) {
        state.withLock { $0 = ($0.version + 1, settings, effects) }
    }

    /// The settings if they changed since `version`.
    func settings(newerThan version: Int) -> State? {
        state.withLock { $0.version != version ? $0 : nil }
    }
}

/// One file's ReplayGain tags, read after its item is created.
final class ItemTags: @unchecked Sendable {
    private let state: OSAllocatedUnfairLock<(version: Int, tags: ReplayGainTags?)>

    init(_ tags: ReplayGainTags? = nil) { state = OSAllocatedUnfairLock(initialState: (0, tags)) }

    func set(_ tags: ReplayGainTags?) { state.withLock { $0 = ($0.version + 1, tags) } }

    func tags(newerThan version: Int) -> (version: Int, tags: ReplayGainTags?)? {
        state.withLock { $0.version != version ? $0 : nil }
    }

    /// The tags in the first megabyte of `url` (local file or the engine's
    /// HTTP stream, whose first pieces are fetched first anyway). A local MP4
    /// (M4A, YouTube files) whose `moov` comes after its audio: its `moov` too.
    static func read(_ url: URL) async -> ReplayGainTags? {
        let length = 1 << 20
        if url.isFileURL {
            guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
            defer { try? handle.close() }
            guard let head = try? handle.read(upToCount: length) else { return nil }
            if let tags = ReplayGainTags.read(head) { return tags }
            guard ReplayGainTags.isMP4(head), let size = try? handle.seekToEnd() else { return nil }
            return ReplayGainTags.readMP4(length: Int64(size)) { offset, count in
                guard (try? handle.seek(toOffset: UInt64(offset))) != nil else { return nil }
                return try? handle.read(upToCount: count)
            }
        }
        var request = URLRequest(url: url, timeoutInterval: 30)
        request.setValue("bytes=0-\(length - 1)", forHTTPHeaderField: "Range")
        guard let (data, _) = try? await URLSession.shared.data(for: request) else { return nil }
        return ReplayGainTags.read(data)
    }
}

/// AutoMix's filters on one item, set from the main thread and read by its
/// tap: a bass cut in dB (0: none) and a high-pass cutoff in Hz (0: none).
/// AutoMix DJ's hand-over too: the end of the item's sound, in its tap's times.
final class BassControl: @unchecked Sendable {
    /// How far the tap has worked.
    struct Reach: Sendable {
        /// Its time at the end of its last buffer.
        var time = 0.0
        var clock = TapClock()
    }

    private let state = OSAllocatedUnfairLock<(gainDB: Float, highPassHz: Float, cut: TapCut?, reach: Reach)>(initialState: (0, 0, nil, Reach()))
    var gainDB: Float {
        get { state.withLock { $0.gainDB } }
        set { state.withLock { $0.gainDB = newValue } }
    }
    var highPassHz: Float {
        get { state.withLock { $0.highPassHz } }
        set { state.withLock { $0.highPassHz = newValue } }
    }
    var cut: TapCut? { state.withLock { $0.cut } }
    var reach: Reach { state.withLock { $0.reach } }

    /// Another item's tap is on its way: what the last one said is void.
    func forgetReach() { state.withLock { $0.reach = Reach() } }

    /// Ends the sound at `cut`. False, and nothing is cut: the tap is past it
    /// already (it works ahead of the sound, by far on some outputs), or its
    /// times have jumped since they were `jumps`.
    func place(_ cut: TapCut, jumps: Int) -> Bool {
        state.withLock {
            guard $0.reach.time <= cut.at, $0.reach.clock.jumps == jumps else { return false }
            $0.cut = cut
            return true
        }
    }

    /// Takes the cut away. True: samples not heard yet are faded out already.
    func removeCut() -> Bool {
        state.withLock {
            defer { $0.cut = nil }
            let past = $0.reach.time
            return $0.cut.map { $0.at < past } ?? false
        }
    }

    /// From the tap, before it works on a buffer ending at `time`: the cut that
    /// falls in it or before it. In one step with `reach`, so that a cut placed
    /// is always applied.
    func reaches(_ time: Double, clock: TapClock) -> TapCut? {
        state.withLock {
            $0.reach = Reach(time: time, clock: clock)
            return $0.cut.flatMap { time > $0.at ? $0 : nil }
        }
    }

    /// Tells where the tap's times are on the sound: `cut` is in the tap's times.
    let probe = TapProbe()
}

extension AVPlayerItem {
    /// A file on disk for AutoMix DJ, its times those of its samples: precise
    /// timing, or a FLAC lands thousands of samples off after a seek; the
    /// spectral algorithm, or the times its tap is told wander by up to 11 ms.
    /// It plays at rate 1. Only for that mode, and not for a `queued` item:
    /// this algorithm makes the hole before it 55 ms longer. `DJTransition`
    /// measures the tap's times, and does with the usual one.
    static func local(_ url: URL, queued: Bool = false) -> AVPlayerItem {
        let item = AVPlayerItem(asset: AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true]))
        if !queued { item.audioTimePitchAlgorithm = .spectral }
        return item
    }
}

/// Puts the equalizer on an item's audio with an `MTAudioProcessingTap`: the
/// samples pass through `EqualizerChain` before output. The tap stays on
/// when the equalizer is off (it then passes the audio through untouched),
/// so turning it on applies at once.
enum EqualizerTap {
    /// `gain`: linear, on top of ReplayGain (a DJ item's scale, a track's trim).
    /// `glide`: the level taken over from the track before.
    static func attach(to item: AVPlayerItem, url: URL, box: EqualizerBox, bass: BassControl? = nil, gain: Float = 1, glide: TapGlide? = nil) {
        let tags = ItemTags()
        bass?.forgetReach()
        Task {
            // A streamed file's tracks are known once its header is read.
            guard let track = try? await item.asset.loadTracks(withMediaType: .audio).first,
                  let mix = makeMix(track: track, box: box, tags: tags, bass: bass, gain: gain, glide: glide) else { return }
            await MainActor.run { item.audioMix = mix }
        }
        Task.detached(priority: .utility) {
            let found = await ItemTags.read(url)
            if let found {
                log.info("ReplayGain: track \(found.trackGain ?? .nan, privacy: .public) dB, album \(found.albumGain ?? .nan, privacy: .public) dB")
            } else {
                log.info("ReplayGain: no tags")
            }
            tags.set(found)
        }
    }

    /// The same with the tags read already, back once the tap is on: a DJ item
    /// is at the wrong level without it. False: it could not be put on.
    @MainActor
    static func attach(to item: AVPlayerItem, tags: ReplayGainTags?, box: EqualizerBox, bass: BassControl, gain: Float) async -> Bool {
        guard let track = try? await item.asset.loadTracks(withMediaType: .audio).first,
              let mix = makeMix(track: track, box: box, tags: ItemTags(tags), bass: bass, gain: gain) else { return false }
        item.audioMix = mix
        return true
    }

    private static func makeMix(track: AVAssetTrack, box: EqualizerBox, tags: ItemTags, bass: BassControl?, gain: Float, glide: TapGlide? = nil) -> AVAudioMix? {
        let context = Unmanaged.passRetained(TapContext(box: box, tags: tags, bass: bass, itemGain: gain, glide: glide)).toOpaque()
        var callbacks = MTAudioProcessingTapCallbacks(
            version: kMTAudioProcessingTapCallbacksVersion_0,
            clientInfo: context,
            init: tapInit, finalize: tapFinalize, prepare: tapPrepare, unprepare: tapUnprepare, process: tapProcess)
        var tap: MTAudioProcessingTap?
        let status = MTAudioProcessingTapCreate(kCFAllocatorDefault, &callbacks, kMTAudioProcessingTapCreationFlag_PostEffects, &tap)
        guard status == noErr, let tap else {
            Unmanaged<TapContext>.fromOpaque(context).release()
            return nil
        }
        let parameters = AVMutableAudioMixInputParameters(track: track)
        parameters.audioTapProcessor = tap
        let mix = AVMutableAudioMix()
        mix.inputParameters = [parameters]
        return mix
    }
}

/// One per tap, owned by it (released in `finalize`).
private final class TapContext {
    let box: EqualizerBox
    let tags: ItemTags
    var chain: EqualizerChain?
    /// The headphone correction, before the user's curve.
    var correction: EqualizerChain?
    var effectsChain: EffectsChain?
    var effects = AudioEffects()
    var fileTags: ReplayGainTags?
    let itemGain: Float
    var gain: Float = 1
    let glide: TapGlide?
    var clock = TapClock()
    var version = -1
    var tagsVersion = -1
    let bass: BassControl?
    /// AutoMix's low shelf, and the gain it is set to.
    var bassChain: EqualizerChain?
    var bassDB: Float = 0
    /// AutoMix's high-pass, and the cutoff it is set to (0: off).
    var highPassChain: EqualizerChain?
    var highPassHz: Float = 0

    init(box: EqualizerBox, tags: ItemTags, bass: BassControl?, itemGain: Float, glide: TapGlide?) {
        self.box = box
        self.tags = tags
        self.bass = bass
        self.itemGain = itemGain
        self.glide = glide
        gain = itemGain
    }
}

private let log = Logger(subsystem: "com.monochrome", category: "equalizer")

private func context(_ tap: MTAudioProcessingTap) -> TapContext {
    Unmanaged<TapContext>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
}

private let tapInit: MTAudioProcessingTapInitCallback = { _, clientInfo, storage in
    storage.pointee = clientInfo
}

private let tapFinalize: MTAudioProcessingTapFinalizeCallback = { tap in
    Unmanaged<TapContext>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).release()
}

private let tapPrepare: MTAudioProcessingTapPrepareCallback = { tap, _, format in
    let f = format.pointee
    let ctx = context(tap)
    // AVPlayer hands taps non-interleaved Float32; anything else passes through.
    let isFloat = f.mFormatFlags & kAudioFormatFlagIsFloat != 0
    let isPlanar = f.mFormatFlags & kAudioFormatFlagIsNonInterleaved != 0
    guard f.mFormatID == kAudioFormatLinearPCM, isFloat, isPlanar, f.mBitsPerChannel == 32 else {
        log.error("Unsupported tap format \(f.mFormatID, privacy: .public), flags \(f.mFormatFlags, privacy: .public): passing through")
        ctx.chain = nil
        return
    }
    ctx.chain = EqualizerChain(sampleRate: f.mSampleRate, channels: Int(f.mChannelsPerFrame))
    ctx.correction = EqualizerChain(sampleRate: f.mSampleRate, channels: Int(f.mChannelsPerFrame))
    ctx.effectsChain = EffectsChain(sampleRate: f.mSampleRate)
    ctx.bassChain = ctx.bass == nil ? nil : EqualizerChain(sampleRate: f.mSampleRate, channels: Int(f.mChannelsPerFrame))
    ctx.bassDB = 0
    ctx.highPassChain = ctx.bass == nil ? nil : EqualizerChain(sampleRate: f.mSampleRate, channels: Int(f.mChannelsPerFrame))
    ctx.highPassHz = 0
    ctx.version = -1
    log.info("Tap ready: \(f.mSampleRate, privacy: .public) Hz, \(f.mChannelsPerFrame, privacy: .public) channels")
}

private let tapUnprepare: MTAudioProcessingTapUnprepareCallback = { tap in
    context(tap).chain = nil
    context(tap).correction = nil
    context(tap).effectsChain = nil
    context(tap).bassChain = nil
    context(tap).highPassChain = nil
}

private let tapProcess: MTAudioProcessingTapProcessCallback = { tap, frames, _, buffers, framesOut, flagsOut in
    var range = CMTimeRange.invalid
    guard MTAudioProcessingTapGetSourceAudio(tap, frames, buffers, flagsOut, &range, framesOut) == noErr else { return }
    let ctx = context(tap)
    guard let chain = ctx.chain, let correction = ctx.correction, let effectsChain = ctx.effectsChain else { return }
    let list = UnsafeMutableAudioBufferListPointer(buffers)
    let start = ctx.clock.start(told: range.start.isNumeric ? range.start.seconds : .nan, rate: chain.sampleRate)
    ctx.clock.advance(Int(framesOut.pointee))
    if let probe = ctx.bass?.probe, let first = list.first?.mData {
        probe.feed(first.assumingMemoryBound(to: Float.self), frames: Int(framesOut.pointee), time: start, rate: chain.sampleRate, clock: ctx.clock)
    }
    var gainChanged = false
    if let fresh = ctx.box.settings(newerThan: ctx.version) {
        chain.configure(fresh.settings)
        effectsChain.configure(fresh.effects)
        let headphone = fresh.effects.headphone
        correction.configure(filters: headphone?.filters.map { $0.biquad(sampleRate: chain.sampleRate) } ?? [],
                             preampDB: headphone?.preamp ?? 0, enabled: headphone != nil)
        ctx.effects = fresh.effects
        ctx.version = fresh.version
        gainChanged = true
        log.info("Settings applied: enabled \(fresh.settings.enabled, privacy: .public), preset \(fresh.settings.preset ?? "custom", privacy: .public)")
    }
    if let fresh = ctx.tags.tags(newerThan: ctx.tagsVersion) {
        ctx.fileTags = fresh.tags
        ctx.tagsVersion = fresh.version
        gainChanged = true
    }
    if gainChanged { ctx.gain = ctx.effects.gain(for: ctx.fileTags) * ctx.itemGain }
    if let bassChain = ctx.bassChain, let wanted = ctx.bass?.gainDB, abs(wanted - ctx.bassDB) > 0.25 {
        // Small steps: the swap is spread over a few buffers, without clicks.
        ctx.bassDB += max(-3, min(3, wanted - ctx.bassDB))
        bassChain.configure(filters: [.shelf(low: true, frequency: 180, q: 0.7, gainDB: Double(ctx.bassDB), sampleRate: bassChain.sampleRate)],
                            preampDB: 0, enabled: ctx.bassDB < -0.25)
    }
    if let highPassChain = ctx.highPassChain, let wanted = ctx.bass?.highPassHz, abs(wanted - ctx.highPassHz) > 1 {
        // Set by the main thread in small steps: the sweep stays smooth. Off
        // keeps a filter configured, so its state is not reallocated.
        ctx.highPassHz = wanted
        let on = wanted > 20
        highPassChain.configure(filters: [.highPass(frequency: Double(on ? wanted : 20), sampleRate: highPassChain.sampleRate)],
                                preampDB: 0, enabled: on)
    }
    let frames = Int(framesOut.pointee)
    // Per channel, without building an array (no allocation on the render thread).
    // Normalization first (it mostly lowers the level), then the headphone correction and the curve.
    let gain = ctx.gain * (ctx.glide?.gain(at: start) ?? 1)
    // Before the filters: the two halves of a hand-over then add up exactly after them.
    let cut = ctx.bass?.reaches(start + Double(frames) / chain.sampleRate, clock: ctx.clock)
    var c = 0
    while c < list.count {
        if let samples = list[c].mData?.assumingMemoryBound(to: Float.self) {
            if gain != 1 {
                var i = 0
                while i < frames { samples[i] *= gain; i += 1 }
            }
            if let cut {
                var i = 0
                while i < frames { samples[i] *= cut.gain(at: start + Double(i) / chain.sampleRate); i += 1 }
            }
            ctx.bassChain?.process(channel: c, samples, frames: frames)
            ctx.highPassChain?.process(channel: c, samples, frames: frames)
            correction.process(channel: c, samples, frames: frames)
            chain.process(channel: c, samples, frames: frames)
        }
        c += 1
    }
    // Then the stereo image (needs both channels at once).
    if !ctx.effects.isNeutral {
        let channels = list.compactMap { $0.mData?.assumingMemoryBound(to: Float.self) }
        effectsChain.process(channels, frames: frames, gain: 1)
    }
}
