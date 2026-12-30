import Accelerate
import AVFoundation

/// The incoming's phrase, taken out of its music where the system can.
enum DJVoice {
    /// The score from which a phrase is alone in its track already.
    static let bare: Float = 0.6

    struct Take {
        /// Sample 0 is where the voice comes in, less `head`.
        var channels: [DJSamples]
        var head: Int
        var phrase: DJPhrase
        /// Mean energy while it speaks.
        var energy: Float
    }

    /// `window`: the phrase with half a second before it and one after.
    /// `ringing`: it goes away into an echo, that hides where it is cut; else it must stop by itself, and one word of it too.
    static func prepare(_ window: DJWindow, clip: DJClip, beat: Double, rate: Double, ringing: Bool = false) throws -> Take {
        var voice = window.channels
        #if !os(tvOS)
        if let alone = isolate(window.channels, rate: rate) {
            let mix = window.channels.map { DJEffects.energy($0, 0, $0.count) }.reduce(0, +)
            let kept = alone.map { DJEffects.energy($0, 0, $0.count) }.reduce(0, +)
            // Mostly music: what is left of it would only be scraps.
            guard DJEffects.dB(kept) - DJEffects.dB(mix) > -10 else { throw DJRefusal("no clear voice in the phrase") }
            voice = alone
        } else if clip.score <= bare {
            // The system refused: the music would come with it.
            throw DJRefusal("the voice cannot be isolated")
        }
        #endif
        let n = voice[0].count, hop = Int(rate / 100)
        let mono = DJWindow(start: 0, channels: voice).mono
        let speech = DJEffects.filter(mono, DJEffects.section(highPass: true, cutoff: 250, q: 0.7071, rate: rate)
            + DJEffects.section(highPass: false, cutoff: 4000, q: 0.7071, rate: rate))
        // 30 ms windows every 10 ms.
        let level = (0..<max(0, n / hop - 2)).map { DJEffects.dB(DJEffects.energy(speech, $0 * hop, ($0 + 3) * hop)) }
        guard level.count > 20 else { throw DJRefusal("phrase too short") }
        let loud = level.sorted()[level.count * 95 / 100], threshold = loud - 14
        var words: [(from: Int, to: Int)] = []
        for (k, l) in level.enumerated() where l > threshold {
            if let last = words.last, k - last.to <= 5 { words[words.count - 1].to = k } else { words.append((k, k)) }
        }
        words.removeAll { $0.to - $0.from < 7 }
        // Those of the clip, not what sticks out from the half second around it.
        let margin = Int(0.35 * 100)
        words.removeAll { $0.from < (ringing ? 3 : margin - 25) || $0.from > level.count - margin }
        guard let first = words.first else { throw DJRefusal("no word in the phrase") }
        let head = Int(0.02 * rate), zero = max(0, (first.from + 1) * hop - Int(0.01 * rate)), longest = Int(min(8, clip.beats + 1.5) * beat)
        // Cut where the voice has gone down, all of it as it will be heard.
        let heard = DJEffects.filter(mono, DJEffects.section(highPass: true, cutoff: 200, q: 0.7071, rate: rate))
        func loudness(_ at: Int) -> Double { DJEffects.dB(DJEffects.energy(heard, at, at + 3 * hop)) }
        let top = words.map { loudness(($0.from + $0.to) / 2 * hop) }.max() ?? 0
        // Whole words only, up to the last one that dies away.
        let whole = words.filter { ($0.to + 5) * hop - zero <= longest }
        let last = whole.last { loudness(min(n, ($0.to + 5) * hop) - 2 * hop) < top - 11 } ?? whole.last ?? first
        let end = ringing ? min(n - 1, (last.to + 5) * hop, zero + longest) : min(n, (last.to + 5) * hop)
        guard end - zero <= longest, end < n else { throw DJRefusal("the phrase runs on") }
        // The word to hammer: short enough to be whole within a beat, and strong.
        func energy(_ w: (from: Int, to: Int)) -> Double { level[w.from...w.to].reduce(0, +) / Double(w.to - w.from + 1) }
        let fitting = words.filter { ($0.to - $0.from + 4) * hop <= Int(beat) && $0.to <= last.to }, clear = fitting.filter { loudness(($0.to + 2) * hop) < top - 11 }
        let short = clear.isEmpty ? fitting : clear
        let word = short.max { energy($0) + Double($0.to - $0.from) * 0.2 < energy($1) + Double($1.to - $1.from) * 0.2 } ?? first
        let from = max(0, (word.from + 1) * hop - Int(0.01 * rate) - zero)
        // None short enough: cut where that one is the quietest.
        let least = word.from + Int(0.4 * beat) / hop, most = min(level.count - 1, word.from + Int(beat) / hop - 4)
        let stop = short.isEmpty && most > least ? (least...most).min { level[$0] < level[$1] }! : word.to
        guard Double(end - zero) > 0.5 * beat else { throw DJRefusal("no word in the phrase") }
        guard ringing || max(loudness((stop + 2) * hop), loudness(end - 2 * hop)) < top - 11 else { throw DJRefusal("no word short enough in the phrase") }
        let phrase = DJPhrase(beats: Double(end - zero) / beat, word: Double(from) / beat,
                              wordBeats: min(1, Double((stop - word.from + 4) * hop) / beat))
        let a = max(0, zero - head), b = min(n, end + Int(0.1 * rate))
        var spoken: Float = 0, count: Float = 0
        for w in words where w.to <= last.to {
            spoken += DJEffects.energy(mono, w.from * hop, w.to * hop) * Float(w.to - w.from)
            count += Float(w.to - w.from)
        }
        return Take(channels: voice.map { DJSamples($0[a..<b]) }, head: zero - a, phrase: phrase, energy: spoken / max(1, count))
    }

    #if !os(tvOS)
    /// The system's voice isolation, offline; nil when it is missing.
    static func isolate(_ channels: [DJSamples], rate: Double) -> [DJSamples]? {
        let n = channels[0].count
        let kind = AudioComponentDescription(componentType: kAudioUnitType_Effect, componentSubType: kAudioUnitSubType_AUSoundIsolation,
                                             componentManufacturer: kAudioUnitManufacturer_Apple, componentFlags: 0, componentFlagsMask: 0)
        guard withUnsafePointer(to: kind, { AudioComponentFindNext(nil, $0) }) != nil,
              let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2),
              let input = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(n)),
              let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4096) else { return nil }
        let engine = AVAudioEngine(), player = AVAudioPlayerNode(), effect = AVAudioUnitEffect(audioComponentDescription: kind)
        engine.attach(player)
        engine.attach(effect)
        guard (try? engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 4096)) != nil else { return nil }
        engine.connect(player, to: effect, format: format)
        engine.connect(effect, to: engine.mainMixerNode, format: format)
        // 0: high quality, from iOS 18 and macOS 15; 1: the only one before.
        var type: Float = 1
        if #available(iOS 18, macOS 15, *) { type = 0 }
        guard AudioUnitSetParameter(effect.audioUnit, AudioUnitParameterID(kAUSoundIsolationParam_SoundToIsolate), kAudioUnitScope_Global, 0, type, 0) == noErr,
              AudioUnitSetParameter(effect.audioUnit, AudioUnitParameterID(kAUSoundIsolationParam_WetDryMixPercent), kAudioUnitScope_Global, 0, 100, 0) == noErr
        else { return nil }
        input.frameLength = AVAudioFrameCount(n)
        for c in 0..<2 {
            channels[min(c, channels.count - 1)].withUnsafeBufferPointer { input.floatChannelData![c].update(from: $0.baseAddress!, count: n) }
        }
        guard (try? engine.start()) != nil else { return nil }
        defer { engine.stop() }
        player.scheduleBuffer(input)
        player.play()
        // Its delay is a fraction of a sample over a whole number: rounded, 11 µs at most, it only plays words.
        let delay = Int((effect.auAudioUnit.latency * rate).rounded())
        var out = [DJSamples](repeating: [], count: 2)
        while out[0].count < n + delay {
            guard !Task.isCancelled, (try? engine.renderOffline(4096, to: output)) == .success, output.frameLength > 0 else { return nil }
            for c in 0..<2 { out[c].append(UnsafeBufferPointer(start: output.floatChannelData![c], count: Int(output.frameLength))) }
        }
        return out.map { DJSamples($0[delay..<delay + n]) }
    }
    #endif
}
