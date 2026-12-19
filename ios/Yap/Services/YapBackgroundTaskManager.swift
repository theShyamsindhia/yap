import BackgroundTasks
import Foundation
import UIKit

/// Where a job reports how far along it is.
@MainActor
final class YapBackgroundProgress {
    fileprivate var onUpdate: ((Double, String?) -> Void)?
    private(set) var fraction: Double = 0

    /// - Parameters:
    ///   - fraction: `0...1`. Never moves backwards.
    ///   - message: a short status line, shown under the title in the system's progress UI.
    func report(_ fraction: Double, message: String? = nil) {
        self.fraction = max(self.fraction, min(1, max(0, fraction)))
        onUpdate?(self.fraction, message)
    }
}

/// Long work that should finish even if the user leaves Yap.
///
/// On iOS 26 and later each job runs as a `BGContinuedProcessingTask`: the system shows its
/// own progress indicator and keeps Yap running in the background until the job is done.
/// Where that is not available (iOS 17–25, the Simulator, Background App Refresh turned
/// off, or the system declining the request) the same job runs in the foreground, with a
/// short `beginBackgroundTask` grace period if the user leaves.
@MainActor
final class YapBackgroundTaskManager {
    static let shared = YapBackgroundTaskManager()

    enum Kind: String, CaseIterable {
        case modelDownload = "com.yap-dictate.ios.continued.model-download"
        case sessionFinalize = "com.yap-dictate.ios.continued.session-finalize"

        var identifier: String { rawValue }
    }

    /// How the most recent job of a kind was run.
    enum Route: Equatable {
        case continuedProcessing
        case foreground(reason: String)
    }

    typealias Operation = @MainActor (YapBackgroundProgress) async -> Bool

    private final class Job {
        let title: String
        let subtitle: String
        let operation: Operation
        let progress: YapBackgroundProgress
        var continuation: CheckedContinuation<Bool, Never>?
        var work: Task<Void, Never>?
        /// Set once the job has started, so it can never run twice.
        var started = false

        init(title: String, subtitle: String, progress: YapBackgroundProgress, operation: @escaping Operation) {
            self.title = title
            self.subtitle = subtitle
            self.progress = progress
            self.operation = operation
        }
    }

    /// How long a submitted request may wait for the system before Yap runs it itself.
    private static let launchGracePeriod: TimeInterval = 4

    private var jobs: [Kind: Job] = [:]
    private var registered: Set<Kind> = []
    private(set) var lastRoute: [Kind: Route] = [:]

    private init() {}

    // MARK: - Registration

    /// Registers the launch handlers. Has to run before the app finishes launching.
    func registerHandlers() {
        guard #available(iOS 26.0, *) else { return }
        for kind in Kind.allCases where !registered.contains(kind) {
            let didRegister = BGTaskScheduler.shared.register(
                forTaskWithIdentifier: kind.identifier,
                using: .main
            ) { task in
                MainActor.assumeIsolated {
                    guard let continued = task as? BGContinuedProcessingTask else {
                        task.setTaskCompleted(success: false)
                        return
                    }
                    YapBackgroundTaskManager.shared.launch(continued, kind: kind)
                }
            }
            if didRegister {
                registered.insert(kind)
            }
        }
    }

    func isRunning(_ kind: Kind) -> Bool {
        jobs[kind] != nil
    }

    // MARK: - Running Jobs

    /// Runs `operation` to completion and returns what it returned. Returns `false` straight
    /// away if a job of this kind is already running.
    func run(
        _ kind: Kind,
        title: String,
        subtitle: String,
        operation: @escaping Operation
    ) async -> Bool {
        guard jobs[kind] == nil else { return false }
        let job = Job(title: title, subtitle: subtitle, progress: YapBackgroundProgress(), operation: operation)
        jobs[kind] = job
        return await withCheckedContinuation { continuation in
            job.continuation = continuation
            submit(job, kind: kind)
        }
    }

    /// Stops a running job. Its operation sees task cancellation and should return `false`.
    func cancel(_ kind: Kind) {
        guard let job = jobs[kind] else { return }
        if let work = job.work {
            work.cancel()
        } else {
            // Still waiting on the system: withdraw the request.
            job.started = true
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: kind.identifier)
            finish(kind, job: job, success: false)
        }
    }

    private func submit(_ job: Job, kind: Kind) {
        guard #available(iOS 26.0, *) else {
            runInForeground(job, kind: kind, reason: "iOS 26 or later is needed")
            return
        }
        guard registered.contains(kind) else {
            runInForeground(job, kind: kind, reason: "handler not registered")
            return
        }

        let request = BGContinuedProcessingTaskRequest(
            identifier: kind.identifier,
            title: job.title,
            subtitle: job.subtitle
        )
        request.strategy = .queue
        let wantsGPU = BGTaskScheduler.supportedResources.contains(.gpu)
        // `[]` is Swift's spelling of BGContinuedProcessingTaskRequestResourcesDefault.
        request.requiredResources = wantsGPU ? .gpu : []

        do {
            do {
                try BGTaskScheduler.shared.submit(request)
            } catch let error as BGTaskScheduler.Error where wantsGPU && error.code == .notPermitted {
                // The device has a GPU for background work but this build is not entitled
                // to it. The download does not need one, so ask again without.
                request.requiredResources = []
                try BGTaskScheduler.shared.submit(request)
            }
        } catch {
            runInForeground(job, kind: kind, reason: Self.describe(error))
            return
        }

        // With `.queue` the system may hold the task behind others. Do not keep the user
        // waiting on it: after a moment, withdraw the request and do the work directly.
        Task { @MainActor [weak self, weak job] in
            try? await Task.sleep(for: .seconds(Self.launchGracePeriod))
            guard let self, let job, !job.started, self.jobs[kind] === job else { return }
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: kind.identifier)
            self.runInForeground(job, kind: kind, reason: "the system did not start it in time")
        }
    }

    private static func describe(_ error: Error) -> String {
        guard let error = error as? BGTaskScheduler.Error else {
            return error.localizedDescription
        }
        switch error.code {
        case .unavailable: return "unavailable here (Simulator, or Background App Refresh is off)"
        case .tooManyPendingTaskRequests: return "another request is already pending"
        case .notPermitted: return "not permitted for this build"
        case .immediateRunIneligible: return "the system could not start it now"
        @unknown default: return "the system declined (\(error.code.rawValue))"
        }
    }

    // MARK: - Continued Processing (iOS 26+)

    @available(iOS 26.0, *)
    private func launch(_ task: BGContinuedProcessingTask, kind: Kind) {
        guard let job = jobs[kind], !job.started else {
            // Nothing is waiting for this launch (the job already ran in the foreground).
            task.setTaskCompleted(success: false)
            return
        }
        job.started = true
        lastRoute[kind] = .continuedProcessing

        let progress = task.progress
        progress.totalUnitCount = 1000
        progress.completedUnitCount = 0
        let title = job.title
        job.progress.onUpdate = { fraction, message in
            // The system ends a continued task that stops reporting progress.
            progress.completedUnitCount = Int64((fraction * 1000).rounded())
            if let message {
                task.updateTitle(title, subtitle: message)
            }
        }

        let work = Task { @MainActor [weak self] in
            let success = await job.operation(job.progress)
            if success {
                progress.completedUnitCount = progress.totalUnitCount
            }
            task.setTaskCompleted(success: success)
            self?.finish(kind, job: job, success: success)
        }
        job.work = work
        // The user cancelled from the system UI, or the system ran out of patience.
        task.expirationHandler = {
            work.cancel()
        }
    }

    // MARK: - Foreground Fallback

    private func runInForeground(_ job: Job, kind: Kind, reason: String) {
        guard !job.started else { return }
        job.started = true
        lastRoute[kind] = .foreground(reason: reason)

        let grace = GracePeriod()
        let work = Task { @MainActor [weak self] in
            let success = await job.operation(job.progress)
            grace.end()
            self?.finish(kind, job: job, success: success)
        }
        job.work = work
        grace.identifier = UIApplication.shared.beginBackgroundTask(withName: kind.identifier) {
            // Out of background time: stop the work and hand the time back.
            work.cancel()
            grace.end()
        }
    }

    /// The `beginBackgroundTask` allowance that covers a job if the user leaves Yap.
    @MainActor
    private final class GracePeriod {
        var identifier = UIBackgroundTaskIdentifier.invalid

        func end() {
            guard identifier != .invalid else { return }
            UIApplication.shared.endBackgroundTask(identifier)
            identifier = .invalid
        }
    }

    private func finish(_ kind: Kind, job: Job, success: Bool) {
        if jobs[kind] === job {
            jobs[kind] = nil
        }
        job.progress.onUpdate = nil
        let continuation = job.continuation
        job.continuation = nil
        continuation?.resume(returning: success)
    }
}
