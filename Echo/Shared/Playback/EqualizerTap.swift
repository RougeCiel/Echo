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
    private let state = OSAllocatedUnfairLock<(version: Int, tags: ReplayGainTags?)>(initialState: (0, nil))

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
final class BassControl: @unchecked Sendable {
    private let state = OSAllocatedUnfairLock<(gainDB: Float, highPassHz: Float)>(initialState: (0, 0))
    var gainDB: Float {
        get { state.withLock { $0.gainDB } }
        set { state.withLock { $0.gainDB = newValue } }
    }
    var highPassHz: Float {
        get { state.withLock { $0.highPassHz } }
        set { state.withLock { $0.highPassHz = newValue } }
    }
}

/// Puts the equalizer on an item's audio with an `MTAudioProcessingTap`: the
/// samples pass through `EqualizerChain` before output. The tap stays on
/// when the equalizer is off (it then passes the audio through untouched),
/// so turning it on applies at once.
enum EqualizerTap {
    static func attach(to item: AVPlayerItem, url: URL, box: EqualizerBox, bass: BassControl? = nil) {
        let tags = ItemTags()
        Task {
            // A streamed file's tracks are known once its header is read.
            guard let track = try? await item.asset.loadTracks(withMediaType: .audio).first,
                  let mix = makeMix(track: track, box: box, tags: tags, bass: bass) else { return }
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

    private static func makeMix(track: AVAssetTrack, box: EqualizerBox, tags: ItemTags, bass: BassControl?) -> AVAudioMix? {
        let context = Unmanaged.passRetained(TapContext(box: box, tags: tags, bass: bass)).toOpaque()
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
    var gain: Float = 1
    var version = -1
    var tagsVersion = -1
    let bass: BassControl?
    /// AutoMix's low shelf, and the gain it is set to.
    var bassChain: EqualizerChain?
    var bassDB: Float = 0
    /// AutoMix's high-pass, and the cutoff it is set to (0: off).
    var highPassChain: EqualizerChain?
    var highPassHz: Float = 0

    init(box: EqualizerBox, tags: ItemTags, bass: BassControl?) {
        self.box = box
        self.tags = tags
        self.bass = bass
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
    guard MTAudioProcessingTapGetSourceAudio(tap, frames, buffers, flagsOut, nil, framesOut) == noErr else { return }
    let ctx = context(tap)
    guard let chain = ctx.chain, let correction = ctx.correction, let effectsChain = ctx.effectsChain else { return }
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
    if gainChanged { ctx.gain = ctx.effects.gain(for: ctx.fileTags) }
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
    let list = UnsafeMutableAudioBufferListPointer(buffers)
    let frames = Int(framesOut.pointee)
    // Per channel, without building an array (no allocation on the render thread).
    // Normalization first (it mostly lowers the level), then the headphone correction and the curve.
    let gain = ctx.gain
    var c = 0
    while c < list.count {
        if let samples = list[c].mData?.assumingMemoryBound(to: Float.self) {
            if gain != 1 {
                var i = 0
                while i < frames { samples[i] *= gain; i += 1 }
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
