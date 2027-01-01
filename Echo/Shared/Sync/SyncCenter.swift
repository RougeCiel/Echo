import CryptoKit
import EchoKit
import Foundation
import Observation
#if canImport(UIKit)
import UIKit
#endif
#if os(macOS)
import SystemConfiguration
#endif

/// Keeps the library, the history, the recap and the tastes the same on the
/// listener's devices, without a server or an account: through a folder they
/// share (`FolderSync`), and on the same Wi-Fi (`NearbySync`). Each device
/// merges what the others send into its own (`UserLibrary.synced`).
@MainActor
@Observable
final class SyncCenter {
    static let shared = SyncCenter()

    struct Device: Codable, Identifiable, Equatable {
        var id: String
        var name: String
        var platform: String
        /// When its latest snapshot was written.
        var seenAt: Date

        var symbol: String {
            switch platform {
            case "iPad": "ipad"
            case "Mac": "laptopcomputer"
            case "Apple TV": "appletv"
            default: "iphone"
            }
        }
    }

    enum Status: Equatable {
        case idle
        case syncing
        case failed(String)
    }

    // MARK: Settings

    var deviceName: String {
        didSet {
            let trimmed = deviceName.trimmingCharacters(in: .whitespacesAndNewlines)
            defaults.set(trimmed.isEmpty ? nil : trimmed, forKey: Keys.name)
            if nearbyEnabled { startNearby() }
            localChanged()
        }
    }
    /// « iCloud Drive › Echo », nil without a shared folder.
    private(set) var folderName: String?
    var nearbyEnabled: Bool {
        didSet {
            guard nearbyEnabled != oldValue else { return }
            defaults.set(nearbyEnabled, forKey: Keys.nearby)
            if nearbyEnabled { startNearby(); syncNow() } else { nearby.stop() }
        }
    }
    /// « Recevoir les téléchargements »: copies here those of the devices near.
    var receivesDownloads: Bool {
        didSet {
            guard receivesDownloads != oldValue else { return }
            defaults.set(receivesDownloads, forKey: Keys.downloads)
            lacksSpace = false
            if receivesDownloads {
                DownloadManager.shared.forgetDeclined()
                Task { await fetchDownloads() }
            } else {
                DownloadManager.shared.stopReceiving()
            }
        }
    }
    /// Some of their downloads do not fit on this device.
    private(set) var lacksSpace = false
    /// The pairing code shown, "ABCD-EFGH-JKLM".
    private(set) var code: String

    // MARK: State

    /// The other devices met, most recently heard of first.
    private(set) var devices: [Device] = []
    private(set) var status: Status = .idle
    private(set) var lastSync: Date?
    /// Devices of this code on the network right now (names by id).
    private(set) var nearbyNow: [String: String] = [:]

    var isOn: Bool { folderName != nil || nearbyEnabled }
    var isSyncing: Bool { status == .syncing }

    @ObservationIgnored let deviceId: String
    @ObservationIgnored private let defaults = UserDefaults.standard
    @ObservationIgnored private let nearby = NearbySync()
    @ObservationIgnored private var folder: URL?
    @ObservationIgnored private var key: SymmetricKey
    /// The other devices' listening numbers, by id, and their files' dates.
    @ObservationIgnored private var peers: [String: PeerState] = [:]
    @ObservationIgnored private var folderDates: [String: Date] = [:]
    @ObservationIgnored private var lastWritten: (core: Data, stats: Data, at: Date)?
    @ObservationIgnored private var pushTask: Task<Void, Never>?
    @ObservationIgnored private var pollTask: Task<Void, Never>?
    @ObservationIgnored private var again = false
    @ObservationIgnored private var fetching = false
    /// What the devices near keep, asked for once a minute at most.
    @ObservationIgnored private var listings: (at: Date, peers: Set<String>, task: Task<[NearbyDownloads], Never>)?
    @ObservationIgnored private var started = false

    private struct PeerState: Codable {
        var device: Device
        var stats: ListeningStats
    }

    private enum Keys {
        static let id = "sync.deviceId", name = "sync.deviceName", nearby = "sync.nearby"
        static let downloads = "sync.downloads"
        static let code = "sync.code", folder = "sync.folderBookmark"
    }

    private init() {
        let defaults = UserDefaults.standard
        if let id = defaults.string(forKey: Keys.id) {
            deviceId = id
        } else {
            deviceId = UUID().uuidString
            defaults.set(deviceId, forKey: Keys.id)
        }
        deviceName = defaults.string(forKey: Keys.name) ?? Self.defaultName
        nearbyEnabled = defaults.bool(forKey: Keys.nearby)
        receivesDownloads = defaults.bool(forKey: Keys.downloads)
        let pairing: String
        if let saved = defaults.string(forKey: Keys.code), let valid = SyncCode.normalized(saved) {
            pairing = valid
        } else {
            pairing = SyncCode.generate()
            defaults.set(pairing, forKey: Keys.code)
        }
        code = pairing
        key = SyncCode.key(for: pairing)
    }

    // MARK: Life

    /// At launch: the other devices' numbers, the folder, the network, then a first sync.
    func start() {
        guard !started else { return }
        started = true
        loadState()
        if let bookmark = defaults.data(forKey: Keys.folder), let resolved = FolderSync.resolve(bookmark) {
            folder = resolved.url
            folderName = FolderSync.displayName(of: resolved.url)
            if let fresh = resolved.refreshed { defaults.set(fresh, forKey: Keys.folder) }
        }
        nearby.payload = { [weak self] in self?.sealedSnapshot() }
        nearby.answer = { [weak self] data in await self?.answer(to: data) }
        nearby.onReceive = { [weak self] data in self?.receive(sealed: data) }
        nearby.onMeeting = { [weak self] in Task { await self?.fetchFromNearby() } }
        nearby.onPeersChanged = { [weak self] in
            guard let self else { return }
            self.nearbyNow = self.nearby.peers.mapValues(\.name)
        }
        if nearbyEnabled { startNearby() }
        becameActive()
    }

    /// Back in front: what changed elsewhere, then a look every minute.
    func becameActive() {
        guard started else { return }
        syncNow()
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
                guard !Task.isCancelled else { return }
                self?.syncNow()
            }
        }
    }

    /// Leaving: this device's latest written for the others, no more polling.
    func wentInactive() {
        pollTask?.cancel()
        pollTask = nil
        pushTask?.cancel()
        pushTask = nil
        guard started, let folder else { return }
        writeFolder(folder, force: false)
    }

    /// The library or the tastes changed here: sent to the others shortly.
    func localChanged() {
        guard started, isOn else { return }
        pushTask?.cancel()
        pushTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled else { return }
            self?.syncNow()
        }
    }

    // MARK: Settings actions

    func chooseFolder(_ url: URL) {
        guard let bookmark = FolderSync.bookmark(for: url) else {
            status = .failed("Ce dossier ne peut pas être gardé. Choisissez-en un autre.")
            return
        }
        defaults.set(bookmark, forKey: Keys.folder)
        folder = url
        folderName = FolderSync.displayName(of: url)
        folderDates = [:]
        lastWritten = nil
        syncNow()
    }

    func stopFolder() {
        defaults.removeObject(forKey: Keys.folder)
        folder = nil
        folderName = nil
        folderDates = [:]
        if case .failed = status { status = .idle }
    }

    /// Joins another device's code. False when it is not a code.
    @discardableResult
    func useCode(_ text: String) -> Bool {
        guard let valid = SyncCode.normalized(text) else { return false }
        guard valid != code else { return true }
        code = valid
        key = SyncCode.key(for: valid)
        defaults.set(valid, forKey: Keys.code)
        if nearbyEnabled { startNearby() }
        return true
    }

    private func startNearby() {
        nearby.start(tag: SyncCode.tag(for: code), deviceId: deviceId, name: deviceName)
    }

    // MARK: Sync

    func syncNow() {
        guard started, isOn else { return }
        guard status != .syncing else { again = true; return }
        status = .syncing
        Task { await run() }
    }

    private func run() async {
        var problem: String?
        if let folder {
            StatsStore.shared.flush()
            let ownId = deviceId, known = folderDates
            let read = await Task.detached(priority: .utility) { FolderSync.read(folder: folder, ownId: ownId, known: known) }.value
            if let error = read.error {
                problem = error
            } else {
                folderDates = read.dates
                apply(read.snapshots)
                if let error = writeFolder(folder, force: false) { problem = error }
            }
        }
        if nearbyEnabled, !nearby.peers.isEmpty {
            await nearby.exchangeWithAll()
            // Apart: many may come, the library does not wait for them.
            Task { await fetchFromNearby() }
        }
        status = problem.map { .failed($0) } ?? .idle
        if problem == nil { lastSync = Date() }
        if again {
            again = false
            syncNow()
        }
    }

    /// Writes this device's file when its library or tastes changed, or its
    /// numbers did and the last write is 10 minutes old (they change while playing).
    @discardableResult
    private func writeFolder(_ folder: URL, force: Bool) -> String? {
        let snapshot = makeSnapshot()
        var core = snapshot
        core.stats = ListeningStats()
        core.writtenAt = .distantPast
        guard let coreData = try? core.encoded(), let statsData = try? JSONEncoder().encode(snapshot.stats),
              let data = try? snapshot.encoded() else { return nil }
        let coreDigest = Data(SHA256.hash(data: coreData)), statsDigest = Data(SHA256.hash(data: statsData))
        if !force, let last = lastWritten, last.core == coreDigest,
           last.stats == statsDigest || Date().timeIntervalSince(last.at) < 600 {
            return nil
        }
        let id = deviceId
        lastWritten = (coreDigest, statsDigest, Date())
        Task.detached(priority: .utility) {
            if let error = FolderSync.write(data, deviceId: id, to: folder) {
                await MainActor.run {
                    SyncCenter.shared.lastWritten = nil
                    SyncCenter.shared.status = .failed(error)
                }
            }
        }
        return nil
    }

    private func makeSnapshot() -> SyncSnapshot {
        SyncSnapshot(deviceId: deviceId, deviceName: deviceName, platform: Self.platform,
                     library: LibraryStore.shared.library, stats: StatsStore.shared.own,
                     taste: TasteStore.shared.settings, tasteUpdatedAt: TasteStore.shared.choicesChangedAt)
    }

    private func sealedSnapshot() -> Data? {
        guard let data = try? makeSnapshot().encoded() else { return nil }
        return try? SyncCode.seal(data, with: key)
    }

    private func receive(sealed: Data) {
        // Another code's device, or damaged: nothing to take.
        guard let data = SyncCode.open(sealed, with: key), let snapshot = SyncSnapshot.decode(data) else { return }
        apply([snapshot])
        lastSync = Date()
    }

    // MARK: The DJ's analyses and the downloads

    private func fetchFromNearby() async {
        await fetchAnalyses()
        await fetchDownloads()
    }

    /// What a device near asks for; nil when it sent something else.
    private func answer(to sealed: Data) async -> Data? {
        let key = key, library = DownloadManager.shared.library
        return await Task.detached(priority: .utility) {
            guard let asked = SyncCode.open(sealed, with: key),
                  let reply = DJAnalysesExchange.reply(to: asked, from: DJPreparation.analyses)
                    ?? DownloadsExchange.reply(to: asked, library: library, directory: DownloadManager.directory) else { return nil }
            return try? SyncCode.seal(reply, with: key)
        }.value
    }

    /// Takes from the devices near the analyses this one lacks.
    private func fetchAnalyses() async {
        guard !fetching else { return }
        fetching = true
        defer { fetching = false }
        let key = key
        var found = false
        for peer in Array(nearby.peers.values) {
            var more = true
            while more, nearbyEnabled, key == self.key {
                let limit = DJPreparation.storedLimit, since = DJPreparation.erasedAt
                let asked = await Task.detached(priority: .utility) {
                    DJAnalysesExchange.request(for: DJPreparation.analyses, limit: limit, since: since).flatMap { try? SyncCode.seal($0, with: key) }
                }.value
                guard let asked, let reply = await nearby.ask(peer, asked) else { break }
                let taken = await Task.detached(priority: .utility) {
                    SyncCode.open(reply, with: key).flatMap { DJAnalysesExchange.take($0, in: DJPreparation.analyses, limit: limit) }
                }.value
                if taken != nil { found = true }
                more = taken ?? false
            }
        }
        if found { DJPreparation.shared.refresh() }
    }

    struct NearbyDownloads: Sendable {
        /// The device's.
        let id: String
        let name: String
        let listing: DownloadsExchange.Listing
    }

    /// The downloads of each device near; at once when there is none.
    func downloadsNearby() async -> [NearbyDownloads] {
        guard nearbyEnabled, !nearby.peers.isEmpty else { return [] }
        let peers = Set(nearby.peers.keys)
        if let listings, listings.peers == peers, Date().timeIntervalSince(listings.at) < 50 { return await listings.task.value }
        let task = Task {
            guard let request = DownloadsExchange.listRequest else { return [NearbyDownloads]() }
            // All at once: one that left makes nobody wait.
            let asked = nearby.peers.values.map { peer in
                Task { () -> NearbyDownloads? in
                    guard let data = await ask(peer.id, request),
                          let listing = await Task.detached(priority: .utility, operation: { DownloadsExchange.listing(from: data) }).value else { return nil }
                    return NearbyDownloads(id: peer.id, name: peer.name, listing: listing)
                }
            }
            var found: [NearbyDownloads] = []
            for one in asked { if let one = await one.value { found.append(one) } }
            return found
        }
        listings = (Date(), peers, task)
        return await task.value
    }

    /// A device left: the next download does not count on it.
    func forgetListings() { listings = nil }

    /// Sends a request to a device near, and returns its answer.
    func ask(_ peerId: String, _ request: Data) async -> Data? {
        let key = key
        guard nearbyEnabled, let peer = nearby.peers[peerId],
              let sealed = await Task.detached(priority: .utility, operation: { try? SyncCode.seal(request, with: key) }).value,
              let reply = await nearby.ask(peer, sealed) else { return nil }
        return await Task.detached(priority: .utility) { SyncCode.open(reply, with: key) }.value
    }

    private func fetchDownloads() async {
        guard receivesDownloads else { return }
        let found = await downloadsNearby()
        guard receivesDownloads, !found.isEmpty else { return }
        lacksSpace = !DownloadManager.shared.receive(found.map(\.listing))
    }

    /// Merges what other devices sent into this one.
    private func apply(_ snapshots: [SyncSnapshot]) {
        let others = snapshots.filter { $0.deviceId != deviceId }
        guard !others.isEmpty else { return }
        let library = LibraryStore.shared
        library.replace(with: UserLibrary.synced([library.library] + others.map(\.library)))

        for s in others where (peers[s.deviceId]?.device.seenAt ?? .distantPast) <= s.writtenAt {
            peers[s.deviceId] = PeerState(device: Device(id: s.deviceId, name: s.deviceName, platform: s.platform, seenAt: s.writtenAt),
                                          stats: s.stats)
        }
        publishPeers()

        let taste = TasteStore.shared
        if let newest = others.filter({ $0.taste != nil && $0.tasteUpdatedAt != nil }).max(by: { $0.tasteUpdatedAt! < $1.tasteUpdatedAt! }),
           let changed = newest.tasteUpdatedAt, changed > (taste.choicesChangedAt ?? .distantPast), let settings = newest.taste {
            taste.adoptChoices(of: settings, changedAt: changed)
        }
        saveState()
    }

    private func publishPeers() {
        devices = peers.values.map(\.device).sorted { $0.seenAt > $1.seenAt }
        let all = peers.values.map(\.stats)
        StatsStore.shared.setOthers(all.isEmpty ? nil : all.dropFirst().reduce(all[0]) { $0.adding($1) })
    }

    // MARK: Storage

    private static var stateURL: URL {
        LibraryStore.defaultURL.deletingLastPathComponent().appendingPathComponent("sync-devices.json")
    }

    private func loadState() {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        guard let data = try? Data(contentsOf: Self.stateURL),
              let saved = try? decoder.decode([String: PeerState].self, from: data) else { return }
        peers = saved
        publishPeers()
    }

    private func saveState() {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        guard let data = try? encoder.encode(peers) else { return }
        let url = Self.stateURL
        Task.detached(priority: .utility) { try? data.write(to: url, options: .atomic) }
    }

    /// Forgets a device: its numbers leave the recap. It comes back if it syncs again.
    func forget(_ device: Device) {
        peers[device.id] = nil
        folderDates[device.id] = nil
        publishPeers()
        saveState()
    }

    // MARK: Device

    static var platform: String {
        #if os(macOS)
        "Mac"
        #elseif os(tvOS)
        "Apple TV"
        #else
        UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone"
        #endif
    }

    static var defaultName: String {
        #if os(macOS)
        // Not Host.current(): it can wait on DNS, on the main thread at launch.
        SCDynamicStoreCopyComputerName(nil, nil) as String? ?? "Mac"
        #else
        platform
        #endif
    }
}
