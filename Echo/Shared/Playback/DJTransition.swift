import AVFoundation
import EchoKit
import os

private let log = Logger(subsystem: "com.monochrome", category: "dj")

/// What `DJTransition` needs of the player, and tells it.
@MainActor
protocol DJTransitionDelegate: AnyObject {
    /// The player heard, and the filters of its current item.
    var djPlayer: AVQueuePlayer { get }
    var djBass: BassControl { get }
    var djOutputGain: Float { get }
    /// The current item's time at `seconds` of its file.
    func djItemSeconds(forFile seconds: Double) -> Double
    /// `player` is heard from now on, the outgoing one is silent and to be
    /// stopped. The track shown stays the outgoing one until the drop.
    func djHandedOver(to player: AVQueuePlayer, item: AVPlayerItem, bass: BassControl, bridge: DJBridge)
    /// The incoming track becomes the current one.
    func djDropped(_ bridge: DJBridge, item: AVPlayerItem)
}

/// AutoMix DJ's side of a transition: asks the mixer for it in advance, then
/// starts its file on a second player exactly when the outgoing track reaches
/// the exit. The sound moves at that hand-over, the title at the drop.
///
/// Driven by the player's one-second watch (`watch`). Whatever goes wrong, the
/// outgoing track plays on and AutoMix takes its turn.
@MainActor
final class DJTransition {
    /// The two tracks, by id and by file: another file has its beats elsewhere.
    struct Pair: Equatable {
        var outgoingId: String
        var outgoingFile: URL
        var incomingId: String
        var incomingFile: URL
    }

    private enum State {
        case idle
        case planning
        case planned(DJPlan)
        case rendering(DJPlan)
        case ready(DJPlan, DJBridge)
        case armed(DJPlan, DJBridge)
        /// Heard, before its drop.
        case bridging(DJPlan, DJBridge)
        /// `late`: only for the time it was; a seek back gives it another chance.
        case refused(late: Bool)
    }

    /// The second player while it waits for the exit.
    private struct Armed {
        let player: AVQueuePlayer
        let item: AVPlayerItem
        let bass: BassControl
        /// Set once it is scheduled: the exit on the host clock and in the outgoing item's time.
        var start: CMTime?
        var outgoing: (item: AVPlayerItem, bass: BassControl, exit: Double)?
    }

    /// Caches/Monochrome/DJ: at most the file playing and the one to come, and what was analysed.
    nonisolated static let directory: URL = {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let dir = caches.appendingPathComponent("Monochrome/DJ", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    /// The transitions a last launch left: none is played again. The analyses stay.
    nonisolated static func leftovers() -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.lastPathComponent.hasPrefix("dj-") }
    }

    /// The app's mixer. nil: every pair is left to AutoMix.
    nonisolated static var appMixer: (any DJMixing)? {
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "dj.trivialMixer") { return TrivialMixer() }
        #endif
        let analyses = directory.appendingPathComponent("analysis", isDirectory: true)
        return DJMixer { try await DJAnalyzer.cached($0, in: analyses) }
    }

    /// A track skipped at once is not worth analysing: seconds before the plan.
    private static let settle: Double = 8
    /// The tap works this far ahead at most: cancelled closer to the exit, the
    /// end of the outgoing sound may be faded out already.
    private static let tapAhead: Double = 0.5
    private static let hostClock = CMClockGetHostTimeClock()

    weak var delegate: (any DJTransitionDelegate)?
    private let mixer: (any DJMixing)?
    private let box: EqualizerBox
    private let directory: URL

    private var state = State.idle
    private var pair: Pair?
    private var pairSince: TimeInterval = 0
    /// Seconds left at which AutoMix takes over, set when the pair is first seen there.
    private var answerBy: Double?
    private var plannedAgain = false
    /// The plan, the render or the hand-over under way.
    private var task: Task<Void, Never>?
    private var armed: Armed?
    private var dropObserver: (player: AVPlayer, token: Any)?
    private var tags: (outgoing: ReplayGainTags?, incoming: ReplayGainTags?) = (nil, nil)
    private var request: DJRequest?
    /// The file of the item playing (bridging, or its incoming track since).
    private var playingFile: URL?
    /// The last recipes, the newest last.
    private(set) var recent: [DJRecipe] = []

    init(mixer: (any DJMixing)? = DJTransition.appMixer, box: EqualizerBox, directory: URL = DJTransition.directory) {
        self.mixer = mixer
        self.box = box
        self.directory = directory
    }

    /// The transition is heard, its drop still to come.
    var isBridging: Bool { if case .bridging = state { return true } else { return false } }
    /// The second player is about to start.
    var isArmed: Bool { armed != nil }

    var bridge: DJBridge? {
        switch state {
        case .ready(_, let b), .armed(_, let b), .bridging(_, let b): return b
        default: return nil
        }
    }

    // MARK: Before the exit

    /// Once a second while the outgoing track plays: takes the next step.
    /// True: the transition is DJ's, or not decided yet. False: AutoMix's turn.
    /// `now`: the outgoing file's time; `entered`: where the last mix entered it.
    func watch(_ pair: Pair, now: Double, remaining: Double, entered: Double, trimDB: Float) -> Bool {
        if isBridging || isArmed { return true }
        if pair != self.pair {
            cancel()
            self.pair = pair
            pairSince = ProcessInfo.processInfo.systemUptime
        }
        let answerBy = self.answerBy ?? DJSchedule.answerBy(from: remaining)
        self.answerBy = answerBy
        let stage: DJSchedule.Stage
        switch state {
        case .refused: return false
        case .armed, .bridging: return true
        case .idle:
            if remaining <= answerBy { refuse("too close to the end", late: true); return false }
            let waited = ProcessInfo.processInfo.systemUptime - pairSince
            if waited >= Self.settle || remaining < NextSource.djLead {
                plan(pair, now: now, entered: entered, trimDB: trimDB)
            }
            return true
        case .planning: stage = .planning
        case .planned(let plan): stage = .planned(exit: plan.exit)
        case .rendering(let plan): stage = .rendering(exit: plan.exit)
        case .ready(let plan, let bridge):
            // The normalization changed since: the outgoing's level in the file is wrong.
            if let request, abs(20 * log10(levels.ratio / (request.outgoingGain / request.incomingGain))) > 0.1 {
                delete(bridge.file)
                state = .planned(plan)
                stage = .planned(exit: plan.exit)
            } else {
                stage = .ready(exit: bridge.exit)
            }
        }
        switch DJSchedule.step(stage, now: now, remaining: remaining, answerBy: answerBy) {
        case .wait:
            return true
        case .render:
            guard case .planned(let plan) = state else { return true }
            return render(plan)
        case .arm:
            guard case .ready(let plan, let bridge) = state else { return true }
            arm(plan, bridge)
            return true
        case .missed:
            guard !plannedAgain, remaining >= answerBy + DJSchedule.planAgain else {
                refuse("exit missed", late: true)
                return false
            }
            plannedAgain = true
            drop(readyFile: true)
            plan(pair, now: now, entered: entered, trimDB: trimDB)
            return true
        case .giveUp:
            refuse("not ready in time", late: true)
            return false
        }
    }

    /// These two have no DJ transition (known without the mixer).
    func refuse(_ pair: Pair, _ reason: String) {
        if pair == self.pair, case .refused = state { return }
        cancel()
        self.pair = pair
        refuse(reason, late: false)
    }

    private func refuse(_ reason: String, late: Bool) {
        disarm()
        drop(readyFile: true)
        state = .refused(late: late)
        log.info("No DJ transition: \(reason, privacy: .public)")
    }

    /// Stops the work under way and forgets the transition not heard yet.
    private func drop(readyFile: Bool) {
        task?.cancel()
        task = nil
        if readyFile, !isBridging, let bridge { delete(bridge.file) }
    }

    /// ReplayGain of each, as their taps apply it now.
    private var levels: (outgoing: Float, incoming: Float, ratio: Float) {
        let effects = box.settings(newerThan: .min)?.effects ?? AudioEffects()
        let (o, i) = (effects.gain(for: tags.outgoing), effects.gain(for: tags.incoming))
        return (o, i, o / i)
    }

    private func plan(_ pair: Pair, now: Double, entered: Double, trimDB: Float) {
        guard let mixer else { refuse("no mixer", late: false); return }
        state = .planning
        let recent = recent
        task = Task(priority: .utility) { [weak self] in
            // Before the render: the outgoing's level goes in the file, in the incoming's.
            async let outgoing = ItemTags.read(pair.outgoingFile)
            async let incoming = ItemTags.read(pair.incomingFile)
            let tags = await (outgoing, incoming)
            guard let self, !Task.isCancelled else { return }
            self.tags = tags
            let levels = self.levels
            let request = DJRequest(outgoing: pair.outgoingFile, incoming: pair.incomingFile, earliestExit: now + DJSchedule.planLead,
                                    entered: entered, outgoingGain: levels.outgoing, incomingGain: levels.incoming,
                                    outgoingTrimDB: trimDB, recent: recent,
                                    seed: DJSchedule.seed(outgoing: pair.outgoingId, incoming: pair.incomingId))
            self.request = request
            do {
                let plan = try await mixer.plan(request)
                guard !Task.isCancelled else { return }
                self.task = nil
                self.state = .planned(plan)
                log.info("DJ \(plan.recipe.rawValue, privacy: .public): exit \(plan.exit, privacy: .public) s, drop at \(plan.drop, privacy: .public) s of the next, \(plan.beats, privacy: .public)+\(plan.rampBeats, privacy: .public) beats")
            } catch {
                guard !Task.isCancelled else { return }
                self.task = nil
                self.refuse("\(error)", late: false)
            }
        }
    }

    /// False: refused at once.
    private func render(_ plan: DJPlan) -> Bool {
        guard let mixer, var request else { return false }
        guard ProcessInfo.processInfo.thermalState.rawValue < ProcessInfo.ThermalState.serious.rawValue else {
            refuse("the device is hot", late: false)
            return false
        }
        let free = (try? directory.resourceValues(forKeys: [.volumeAvailableCapacityKey]))?.volumeAvailableCapacity
        if let free, Int64(free) < DJSchedule.bytes(incomingDuration: plan.incoming.duration) + DJSchedule.spareBytes {
            refuse("not enough space", late: false)
            return false
        }
        // As they are now: the listener may have changed the normalization since the plan.
        let levels = levels
        request.outgoingGain = levels.outgoing
        request.incomingGain = levels.incoming
        self.request = request
        state = .rendering(plan)
        let (directory, wanted) = (directory, request)
        task = Task(priority: .utility) { [weak self] in
            do {
                let clock = ContinuousClock.now
                let bridge = try await mixer.render(plan, for: wanted, in: directory)
                guard let self, !Task.isCancelled else {
                    try? FileManager.default.removeItem(at: bridge.file)
                    return
                }
                self.task = nil
                self.state = .ready(plan, bridge)
                log.info("DJ \(bridge.recipe.rawValue, privacy: .public) rendered in \((ContinuousClock.now - clock).description, privacy: .public): exit \(bridge.exit, privacy: .public) s, drop at item \(bridge.drop, privacy: .public) s, trim \(bridge.trimDB, privacy: .public) dB")
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.task = nil
                self.refuse("\(error)", late: false)
            }
        }
        return true
    }

    // MARK: The hand-over

    /// Prepares the second player, schedules it on the host clock at the exit
    /// and has the outgoing item's tap fade out there.
    private func arm(_ plan: DJPlan, _ bridge: DJBridge) {
        guard let delegate else { return }
        let player = AVQueuePlayer()
        // Required by setRate(_:time:atHostTime:).
        player.automaticallyWaitsToMinimizeStalling = false
        player.volume = delegate.djOutputGain
        let item = AVPlayerItem.local(bridge.file)
        let bass = BassControl()
        armed = Armed(player: player, item: item, bass: bass)
        state = .armed(plan, bridge)
        let incomingTags = tags.incoming
        task = Task { [weak self, box] in
            guard await EqualizerTap.attach(to: item, tags: incomingTags, box: box, bass: bass, gain: 1 / DJBridge.scale) else {
                if !Task.isCancelled { self?.refuse("no tap on the transition", late: false) }
                return
            }
            guard !Task.isCancelled else { return }
            player.insert(item, after: nil)
            for _ in 0..<60 where !Task.isCancelled && (player.status != .readyToPlay || item.status != .readyToPlay) {
                try? await Task.sleep(for: .milliseconds(50))
            }
            guard !Task.isCancelled else { return }
            // Seek and preroll need a ready player (preroll throws otherwise).
            guard player.status == .readyToPlay, item.status == .readyToPlay else {
                self?.refuse("the transition does not open", late: false)
                return
            }
            _ = await player.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero)
            guard !Task.isCancelled else { return }
            _ = await withCheckedContinuation { (done: CheckedContinuation<Bool, Never>) in
                player.preroll(atRate: 1) { done.resume(returning: $0) }
            }
            // Just resumed, the outgoing one may take a moment to move.
            for _ in 0..<20 where !Task.isCancelled && self?.outgoingClock == nil {
                try? await Task.sleep(for: .milliseconds(50))
            }
            guard !Task.isCancelled, let late = await self?.tapLateness(bridge), !Task.isCancelled, let self else {
                if !Task.isCancelled {
                    log.error("DJ transition dropped: the outgoing tap's times are unknown")
                    self?.disarm()
                }
                return
            }
            if let clock = self.outgoingClock, let exit = self.delegate?.djItemSeconds(forFile: bridge.exit) {
                await Self.sleep(until: Self.hostTime(of: exit, on: clock) - CMTime(seconds: DJSchedule.startLead, preferredTimescale: 1000))
            }
            guard !Task.isCancelled else { return }
            guard let start = self.schedule(bridge, tapLate: late) else {
                self.disarm()
                return
            }
            // A stall or another output moved the outgoing clock: not on the beat any more.
            await Self.sleep(until: start - CMTime(value: 1, timescale: 1))
            guard !Task.isCancelled else { return }
            guard let clock = self.outgoingClock, let exit = self.armed?.outgoing?.exit,
                  abs((Self.hostTime(of: exit, on: clock) - start).seconds) < 0.002 else {
                log.error("DJ transition dropped: the outgoing clock moved")
                self.disarm()
                return
            }
            // Everything is scheduled: a late main thread is not heard.
            await Self.sleep(until: start + CMTime(value: 1, timescale: 10))
            guard !Task.isCancelled else { return }
            self.handOver()
        }
    }

    /// The outgoing item's clock while it runs at its normal speed.
    private var outgoingClock: CMTimebase? {
        guard let timebase = delegate?.djPlayer.currentItem?.timebase, CMTimebaseGetRate(timebase) == 1 else { return nil }
        return timebase
    }

    private static func hostTime(of seconds: Double, on timebase: CMTimebase) -> CMTime {
        CMSyncConvertTime(CMTime(seconds: seconds, preferredTimescale: 1_000_000_000), from: timebase, to: hostClock)
    }

    private static func sleep(until time: CMTime) async {
        let wait = (time - CMClockGetTime(hostClock)).seconds
        if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
    }

    /// How much later the sound of the outgoing tap's buffers is than their
    /// time says. Tried on several buffers (a held note is found everywhere),
    /// as long as there is time to start.
    private func tapLateness(_ bridge: DJBridge) async -> Double? {
        guard let delegate, let item = delegate.djPlayer.currentItem, let pair else { return nil }
        let probe = delegate.djBass.probe
        let exit = delegate.djItemSeconds(forFile: bridge.exit)
        // An AutoMix composition, past its glide, plays its file at a constant distance.
        let own = (item.asset as? AVURLAsset)?.url
        let (file, shift) = own.map { ($0, 0) } ?? (pair.outgoingFile, bridge.exit - exit)
        while !Task.isCancelled, exit - item.currentTime().seconds > DJSchedule.scheduleLead + 0.2 {
            probe.ask()
            var heard = probe.take()
            for _ in 0..<20 where heard == nil && !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(25))
                heard = probe.take()
            }
            guard let found = heard else { continue }
            let late = await Task.detached(priority: .userInitiated) {
                TapProbe.offset(of: found.samples, time: found.time + shift, rate: found.rate, in: file)
            }.value
            if let late { return late }
        }
        return nil
    }

    /// The exit on the host clock; nil: too late, or the outgoing one is not running.
    private func schedule(_ bridge: DJBridge, tapLate: Double) -> CMTime? {
        guard let delegate, let armed, let item = delegate.djPlayer.currentItem, let clock = outgoingClock else { return nil }
        let exit = delegate.djItemSeconds(forFile: bridge.exit)
        let start = Self.hostTime(of: exit, on: clock)
        let lead = (start - CMClockGetTime(Self.hostClock)).seconds
        guard lead >= DJSchedule.scheduleLead else { return nil }
        armed.player.setRate(1, time: .zero, atHostTime: start)
        let bass = delegate.djBass
        bass.cut = TapCut(at: exit - tapLate)
        self.armed?.start = start
        self.armed?.outgoing = (item, bass, exit)
        log.info("DJ transition armed, \(String(format: "%.2f", lead), privacy: .public) s ahead, the tap \(String(format: "%.2f", tapLate * 1000), privacy: .public) ms late")
        return start
    }

    /// The file has started, the outgoing item is silent.
    private func handOver() {
        guard case .armed(let plan, let bridge) = state, let armed, let start = armed.start, let outgoing = armed.outgoing else { return }
        let late = (CMClockGetTime(Self.hostClock) - start).seconds
        guard armed.player.rate == 1, armed.item.status == .readyToPlay, late < 0.05 || armed.item.currentTime().seconds > 0 else {
            refuse("the transition did not start", late: false)
            return
        }
        if let a = outgoing.item.timebase, let b = armed.item.timebase {
            let host = CMClockGetTime(Self.hostClock)
            let left = CMSyncConvertTime(host, from: Self.hostClock, to: a).seconds - outgoing.exit
            let entered = CMSyncConvertTime(host, from: Self.hostClock, to: b).seconds
            log.info("DJ hand-over: clocks \(String(format: "%.3f", (entered - left) * 1000), privacy: .public) ms apart")
        }
        task?.cancel()
        task = nil
        self.armed = nil
        state = .bridging(plan, bridge)
        release()
        playingFile = bridge.file
        delegate?.djHandedOver(to: armed.player, item: armed.item, bass: armed.bass, bridge: bridge)
        let drop = NSValue(time: CMTime(seconds: bridge.drop, preferredTimescale: 1_000_000_000))
        let token = armed.player.addBoundaryTimeObserver(forTimes: [drop], queue: .main) { [weak self] in
            MainActor.assumeIsolated { self?.reachDrop() }
        }
        dropObserver = (armed.player, token)
    }

    /// Before an action on the player (pause, seek, skip): a hand-over whose
    /// time has come is finished first, the sound has moved already.
    func settleHandOver() {
        guard let start = armed?.start, CMClockGetTime(Self.hostClock) >= start else { return }
        handOver()
    }

    /// The second player will not start; its file stays, for a resume before the exit.
    func disarm() {
        guard case .armed(let plan, let bridge) = state, let armed else { return }
        task?.cancel()
        task = nil
        self.armed = nil
        armed.player.cancelPendingPrerolls()
        armed.player.pause()
        armed.player.removeAllItems()
        state = .ready(plan, bridge)
        guard let start = armed.start, let outgoing = armed.outgoing else { return }
        outgoing.bass.cut = nil
        // Its next buffers may be faded already: made again.
        if (start - CMClockGetTime(Self.hostClock)).seconds < Self.tapAhead, let player = delegate?.djPlayer, player.currentItem === outgoing.item {
            player.seek(to: outgoing.item.currentTime(), toleranceBefore: .zero, toleranceAfter: .zero)
        }
    }

    func setVolume(_ volume: Float) { armed?.player.volume = volume }

    // MARK: From the hand-over on

    /// The drop is heard, or jumped to.
    func reachDrop() {
        guard case .bridging(_, let bridge) = state, let item = delegate?.djPlayer.currentItem else { return }
        stopWatchingDrop()
        state = .idle
        pair = nil
        answerBy = nil
        plannedAgain = false
        // The bridge's: another recipe may have stood in for the plan's.
        recent = Array((recent + [bridge.recipe]).suffix(10))
        delegate?.djDropped(bridge, item: item)
    }

    /// The outgoing track plays from its own file again. `usable`: the
    /// transition may be started once more when its exit comes.
    func leaveBridge(usable: Bool) {
        guard case .bridging(let plan, let bridge) = state else { return }
        stopWatchingDrop()
        if usable {
            playingFile = nil
            state = .ready(plan, bridge)
        } else {
            state = .refused(late: false)
            log.error("DJ transition left: its item failed")
        }
    }

    private func stopWatchingDrop() {
        if let dropObserver { dropObserver.player.removeTimeObserver(dropObserver.token) }
        dropObserver = nil
    }

    /// The listener moved in the outgoing track.
    func seeked() {
        disarm()
        plannedAgain = false
        answerBy = nil
        if case .refused(late: true) = state { state = .idle }
    }

    /// The next track is another one, or the mode changed.
    func cancel() {
        disarm()
        drop(readyFile: true)
        stopWatchingDrop()
        state = .idle
        pair = nil
        answerBy = nil
        plannedAgain = false
    }

    // MARK: Files

    /// The item playing is no longer a DJ one: its file goes.
    func release() {
        guard let file = playingFile else { return }
        playingFile = nil
        // Not at once: it may still fade out.
        Task {
            try? await Task.sleep(for: .seconds(20))
            Self.delete(file)
        }
    }

    private func delete(_ file: URL) { Self.delete(file) }
    private nonisolated static func delete(_ file: URL) { try? FileManager.default.removeItem(at: file) }
}
