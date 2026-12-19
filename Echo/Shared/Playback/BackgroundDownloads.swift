#if os(iOS)
import BackgroundTasks
import UIKit

/// Keeps offline downloads going while the app is in the background (iOS
/// suspends it otherwise, unless music plays):
/// - iOS 26: a continued-processing task, started when a download is asked for,
///   with its progress in the system's UI, until the queue is done;
/// - leaving the app: the 30 s or so iOS grants to finish up;
/// - a processing task, when the device is idle, to resume a queue left unfinished.
@MainActor
enum BackgroundDownloads {
    /// Under the bundle id, as `BGTaskSchedulerPermittedIdentifiers` lists them.
    static let processingIdentifier = "\(Bundle.main.bundleIdentifier ?? "com.monochrome.ios").downloads"
    /// Continued-processing identifiers: this prefix and a unique suffix
    /// (`BGTaskSchedulerPermittedIdentifiers` holds it with a wildcard).
    static let continuedPrefix = "\(processingIdentifier).continued"

    private static var finishingTask: UIBackgroundTaskIdentifier = .invalid
    private static var continuedRunning = false

    /// At launch, before the app finishes launching.
    static func register() {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: processingIdentifier, using: .main) { task in
            MainActor.assumeIsolated { runProcessing(task) }
        }
        NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { didEnterBackground() }
        }
        NotificationCenter.default.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { endFinishingTask() }
        }
    }

    private static var busy: Bool { DownloadManager.shared.hasPendingWork }

    /// A download was asked for (the app is in front): on iOS 26 it goes on in
    /// the background with its progress shown by the system.
    static func downloadsQueued() {
        guard #available(iOS 26.0, *), !continuedRunning, busy else { return }
        let identifier = "\(continuedPrefix).\(UUID().uuidString)"
        let registered = BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: .main) { task in
            MainActor.assumeIsolated {
                guard let task = task as? BGContinuedProcessingTask else { task.setTaskCompleted(success: false); return }
                runContinued(task)
            }
        }
        guard registered else { return }
        let request = BGContinuedProcessingTaskRequest(identifier: identifier, title: "Téléchargements", subtitle: summary())
        request.strategy = .queue
        do {
            try BGTaskScheduler.shared.submit(request)
            continuedRunning = true
        } catch {
            print("Continued processing refused: \(error)")
        }
    }

    @available(iOS 26.0, *)
    private static func runContinued(_ task: BGContinuedProcessingTask) {
        task.progress.totalUnitCount = 1000
        let watch = Task { @MainActor in
            while !Task.isCancelled, busy {
                task.progress.completedUnitCount = Int64(DownloadManager.shared.overallProgress * 1000)
                task.updateTitle("Téléchargements", subtitle: summary())
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
            guard !Task.isCancelled else { return }
            task.progress.completedUnitCount = 1000
            continuedRunning = false
            task.setTaskCompleted(success: true)
        }
        task.expirationHandler = {
            watch.cancel()
            DispatchQueue.main.async {
                continuedRunning = false
                scheduleProcessing()
            }
            task.setTaskCompleted(success: false)
        }
    }

    private static func summary() -> String {
        let jobs = DownloadManager.shared.jobs.filter { if case .failed = $0.state { return false } else { return true } }
        guard let first = jobs.first else { return "Terminé" }
        return jobs.count == 1 ? first.release.title : "\(first.release.title) et \(jobs.count - 1) autre(s)"
    }

    private static func didEnterBackground() {
        guard busy else { return }
        scheduleProcessing()
        guard finishingTask == .invalid else { return }
        finishingTask = UIApplication.shared.beginBackgroundTask(withName: "Echo.downloads") { endFinishingTask() }
        Task { @MainActor in
            while busy, finishingTask != .invalid { try? await Task.sleep(nanoseconds: 1_000_000_000) }
            endFinishingTask()
        }
    }

    private static func endFinishingTask() {
        guard finishingTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(finishingTask)
        finishingTask = .invalid
    }

    /// A queue left unfinished goes on when the device is idle with a network.
    static func scheduleProcessing() {
        let request = BGProcessingTaskRequest(identifier: processingIdentifier)
        request.requiresNetworkConnectivity = true
        request.earliestBeginDate = Date(timeIntervalSinceNow: 5 * 60)
        try? BGTaskScheduler.shared.submit(request)
    }

    private static func runProcessing(_ task: BGTask) {
        DownloadManager.shared.resume()
        let watch = Task { @MainActor in
            while !Task.isCancelled, busy { try? await Task.sleep(nanoseconds: 1_000_000_000) }
            if !Task.isCancelled { task.setTaskCompleted(success: true) }
        }
        task.expirationHandler = {
            watch.cancel()
            DispatchQueue.main.async { scheduleProcessing() }
            task.setTaskCompleted(success: false)
        }
    }
}
#endif
