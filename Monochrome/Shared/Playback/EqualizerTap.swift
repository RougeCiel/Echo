import AVFoundation
import MediaToolbox
import MonochromeKit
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
            box.update(settings)
            if let data = try? JSONEncoder().encode(settings) { UserDefaults.standard.set(data, forKey: Self.key) }
        }
    }

    /// Read by the render threads.
    @ObservationIgnored let box: EqualizerBox

    private init() {
        let saved = UserDefaults.standard.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(EqualizerSettings.self, from: $0) }
        let initial = saved ?? EqualizerSettings()
        settings = initial
        box = EqualizerBox(initial)
    }
}

/// The current settings with a version number, shared between the main
/// thread and the taps' render threads.
final class EqualizerBox: @unchecked Sendable {
    private let state: OSAllocatedUnfairLock<(version: Int, settings: EqualizerSettings)>

    init(_ settings: EqualizerSettings) { state = OSAllocatedUnfairLock(initialState: (0, settings)) }

    func update(_ settings: EqualizerSettings) { state.withLock { $0 = ($0.version + 1, settings) } }

    /// The settings if they changed since `version`.
    func settings(newerThan version: Int) -> (version: Int, settings: EqualizerSettings)? {
        state.withLock { $0.version != version ? $0 : nil }
    }
}

/// Puts the equalizer on an item's audio with an `MTAudioProcessingTap`: the
/// samples pass through `EqualizerChain` before output. The tap stays on
/// when the equalizer is off (it then passes the audio through untouched),
/// so turning it on applies at once.
enum EqualizerTap {
    static func attach(to item: AVPlayerItem, box: EqualizerBox) {
        Task {
            // A streamed file's tracks are known once its header is read.
            guard let track = try? await item.asset.loadTracks(withMediaType: .audio).first,
                  let mix = makeMix(track: track, box: box) else { return }
            await MainActor.run { item.audioMix = mix }
        }
    }

    private static func makeMix(track: AVAssetTrack, box: EqualizerBox) -> AVAudioMix? {
        let context = Unmanaged.passRetained(TapContext(box: box)).toOpaque()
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
    var chain: EqualizerChain?
    var version = -1

    init(box: EqualizerBox) { self.box = box }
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
    ctx.version = -1
    log.info("Tap ready: \(f.mSampleRate, privacy: .public) Hz, \(f.mChannelsPerFrame, privacy: .public) channels")
}

private let tapUnprepare: MTAudioProcessingTapUnprepareCallback = { tap in
    context(tap).chain = nil
}

private let tapProcess: MTAudioProcessingTapProcessCallback = { tap, frames, _, buffers, framesOut, flagsOut in
    guard MTAudioProcessingTapGetSourceAudio(tap, frames, buffers, flagsOut, nil, framesOut) == noErr else { return }
    let ctx = context(tap)
    guard let chain = ctx.chain else { return }
    if let fresh = ctx.box.settings(newerThan: ctx.version) {
        chain.configure(fresh.settings)
        ctx.version = fresh.version
        log.info("Settings applied: enabled \(fresh.settings.enabled, privacy: .public), preset \(fresh.settings.preset ?? "custom", privacy: .public)")
    }
    let list = UnsafeMutableAudioBufferListPointer(buffers)
    let channels = list.compactMap { $0.mData?.assumingMemoryBound(to: Float.self) }
    chain.process(channels, frames: Int(framesOut.pointee))
}
