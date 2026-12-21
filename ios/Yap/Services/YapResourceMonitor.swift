import Combine
import Darwin
import Foundation
import UIKit
import YapCore
import YapTelemetry

// What Yap costs this iPhone: memory, CPU, heat and battery, sampled a few times a minute
// and written down as numbers (`YapResourceTelemetryStore`). Only the Yap app does this.
// The keyboard, the Live Activity and the locked camera are separate processes with tight
// memory limits of their own, and none of this is built into them.

// MARK: - Reading The Process

/// Reads this process's memory and CPU from the kernel.
enum YapProcessResourceSampler {
    /// The physical memory footprint in MB: what iOS holds against Yap's memory limit, and
    /// what Xcode's memory gauge shows. Resident size only when the footprint is not given.
    static func memoryFootprintMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { raw in
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), raw, &count)
            }
        }
        guard result == KERN_SUCCESS else { return residentSizeMB() }
        let bytes = info.phys_footprint > 0 ? UInt64(info.phys_footprint) : UInt64(info.resident_size)
        return Double(bytes) / (1024 * 1024)
    }

    private static func residentSizeMB() -> Double {
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { raw in
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), raw, &count)
            }
        }
        guard result == KERN_SUCCESS else { return 0 }
        return Double(info.resident_size) / (1024 * 1024)
    }

    /// CPU across every thread that is not idle, where 100 is one core kept busy.
    ///
    /// `task_threads` hands over a list the kernel allocated in this process, and a port
    /// right for every thread in it. Both are given back before this returns, whatever
    /// happens in between: kept, they would be a leak every time a sample is taken.
    static func cpuPercent() -> Double {
        var threads: thread_act_array_t?
        var count: mach_msg_type_number_t = 0
        guard task_threads(mach_task_self_, &threads, &count) == KERN_SUCCESS, let threads else { return 0 }
        defer {
            for index in 0..<Int(count) {
                mach_port_deallocate(mach_task_self_, threads[index])
            }
            vm_deallocate(
                mach_task_self_,
                vm_address_t(UInt(bitPattern: threads)),
                vm_size_t(Int(count) * MemoryLayout<thread_act_t>.stride)
            )
        }

        var total = 0.0
        for index in 0..<Int(count) {
            var info = thread_basic_info()
            var infoCount = mach_msg_type_number_t(MemoryLayout<thread_basic_info>.size / MemoryLayout<integer_t>.size)
            let result = withUnsafeMutablePointer(to: &info) { pointer in
                pointer.withMemoryRebound(to: integer_t.self, capacity: Int(infoCount)) { raw in
                    thread_info(threads[index], thread_flavor_t(THREAD_BASIC_INFO), raw, &infoCount)
                }
            }
            // A thread that ended between the two calls just is not counted.
            guard result == KERN_SUCCESS, info.flags & TH_FLAGS_IDLE == 0 else { continue }
            total += Double(info.cpu_usage) / Double(TH_USAGE_SCALE) * 100.0
        }
        return total.isFinite ? max(0, total) : 0
    }
}

// MARK: - Monitor

/// Why a sample was taken when it was.
enum YapResourceSampleTrigger: String {
    case launch
    case timer
    case foreground
    case background
    case memoryWarning
    case thermal
    case activity
    case manual
}

/// Why what was measured is being sent to the Mac.
enum YapResourceFlushReason: String {
    case afterSync = "after_sync"
    case periodic
    case workloadEnded = "workload_ended"
    case background
    case manual
}

/// How sending the Primary Sync Mac the samples stands, for the Resource Usage card.
struct YapResourceTelemetrySyncStatus: Equatable {
    /// When that Mac last took samples. `nil` when it never has.
    var lastSyncedAt: Date?
    var isSyncing = false
    /// Why the last go did not get through, in a sentence. `nil` when it did.
    var lastFailure: String?
}

/// Samples Yap's memory, CPU, heat and battery and keeps the day's samples.
///
/// It is meant to cost nothing that shows up in what it measures:
/// - a sample every 30 seconds in the foreground, every 10 while Yap is dictating,
///   recording, listening, telling speakers apart, reading a photo or showing the camera;
/// - one more the moment something happens: Yap comes forward or goes back, iOS warns
///   about memory, the phone gets warmer or cooler, a recording starts or stops;
/// - no timer at all in the background, unless a recording is keeping Yap running there;
/// - the kernel is read and the file written off the main thread, and nothing is published
///   to SwiftUI unless the Resource Usage card is on screen.
@MainActor
final class YapResourceMonitor: ObservableObject {
    static let shared = YapResourceMonitor()

    static let activeIntervalSeconds: TimeInterval = 10
    static let idleIntervalSeconds: TimeInterval = 30
    /// Two samples asked for by events are never closer together than this: events that
    /// close are one moment, and one sample tells of it.
    static let minEventGapSeconds: TimeInterval = 0.25
    /// What was measured goes to the Mac at least this often while Yap is running.
    static let periodicFlushSeconds: TimeInterval = 5 * 60
    /// How long after a recording ends its samples are sent: its last ones are in by then.
    static let workloadFlushDelaySeconds: TimeInterval = 3

    /// The day so far. Kept up to date only while the Resource Usage card is on screen.
    @Published private(set) var summary: YapResourceUsageSummary = .empty
    @Published private(set) var lastUpdated: Date?

    /// Sends what was measured to the paired Mac. Set by the app model.
    var flush: ((YapResourceFlushReason) async -> Void)?

    let store: YapResourceTelemetryStore
    private let queue = DispatchQueue(label: "yap.resource.telemetry", qos: .utility)
    private var timer: Timer?
    private var observers: [NSObjectProtocol] = []
    private var isStarted = false
    private var activity: YapResourceActivityTag = .idle
    private var isBackgrounded = false
    private var lastSampleAt: Date?
    private var lastFlushAt = Date()
    private var lastDayKey = ""
    private var uiObservers = 0
    private var pendingFlush: Task<Void, Never>?

    init(store: YapResourceTelemetryStore = .shared) {
        self.store = store
    }

    // MARK: Lifecycle

    /// Starts sampling. Called once, when the app model is made.
    func start() {
        guard !isStarted else { return }
        isStarted = true
        UIDevice.current.isBatteryMonitoringEnabled = true
        isBackgrounded = UIApplication.shared.applicationState == .background

        let center = NotificationCenter.default
        observe(center, UIApplication.didEnterBackgroundNotification) { $0.didEnterBackground() }
        observe(center, UIApplication.willEnterForegroundNotification) { $0.willEnterForeground() }
        observe(center, UIApplication.didReceiveMemoryWarningNotification) { $0.capture(.memoryWarning) }
        observe(center, ProcessInfo.thermalStateDidChangeNotification) { $0.capture(.thermal) }

        let store = self.store
        queue.async {
            store.pruneOldFiles()
        }
        capture(.launch)
        reschedule()
    }

    private func observe(
        _ center: NotificationCenter,
        _ name: Notification.Name,
        _ handler: @escaping @MainActor (YapResourceMonitor) -> Void
    ) {
        // Thermal changes are posted on whatever thread noticed them.
        let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                handler(self)
            }
        }
        observers.append(token)
    }

    private func didEnterBackground() {
        isBackgrounded = true
        capture(.background)
        reschedule()
        // The last chance for a while: iOS gives a few seconds, and this takes one request.
        let hold = YapResourceBackgroundHold(name: "YapResourceTelemetry")
        Task { @MainActor [weak self] in
            await self?.runFlush(.background)
            hold.end()
        }
    }

    private func willEnterForeground() {
        isBackgrounded = false
        capture(.foreground)
        reschedule()
    }

    // MARK: Activity

    /// What Yap is doing changed. A recording starting or stopping gets a sample of its
    /// own, and one that ended has its samples sent to the Mac.
    func setActivity(_ next: YapResourceActivityTag) {
        guard next != activity else { return }
        let previous = activity
        activity = next
        guard isStarted else { return }
        capture(.activity)
        reschedule()
        if previous.isRecording, !next.isRecording {
            scheduleFlush(.workloadEnded, after: Self.workloadFlushDelaySeconds)
        }
    }

    // MARK: Timer

    /// The timer for what Yap is doing now, or none: in the background only a recording
    /// keeps Yap running, and without one there is nothing to wake up for.
    private func reschedule() {
        timer?.invalidate()
        timer = nil
        guard isStarted else { return }
        if isBackgrounded, !activity.isActiveWorkload { return }
        let interval = activity.isActiveWorkload ? Self.activeIntervalSeconds : Self.idleIntervalSeconds
        let next = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.timerFired()
            }
        }
        // iOS may line it up with other work it is waking for anyway.
        next.tolerance = interval * 0.15
        RunLoop.main.add(next, forMode: .common)
        timer = next
    }

    private func timerFired() {
        capture(.timer)
        if Date().timeIntervalSince(lastFlushAt) >= Self.periodicFlushSeconds {
            scheduleFlush(.periodic, after: 0)
        }
    }

    // MARK: Sampling

    /// Takes one sample. What only the main thread may be asked (the battery, whether Yap
    /// is in the background) is read here; the kernel is read and the file written on the
    /// monitor's own queue.
    private func capture(_ trigger: YapResourceSampleTrigger) {
        guard isStarted else { return }
        let now = Date()
        if let lastSampleAt, trigger != .timer, now.timeIntervalSince(lastSampleAt) < Self.minEventGapSeconds {
            return
        }
        lastSampleAt = now

        let device = UIDevice.current
        let level = device.batteryLevel
        let process = ProcessInfo.processInfo
        let reading = Reading(
            timestamp: now,
            activity: activity,
            thermalState: YapResourceThermalState(process.thermalState),
            // -1 when the battery is not being watched, which is always so in the Simulator.
            batteryLevel: level >= 0 ? Int((level * 100).rounded()) : nil,
            batteryState: Self.batteryState(device.batteryState),
            lowPowerMode: process.isLowPowerModeEnabled,
            isBackgrounded: isBackgrounded
        )
        let store = self.store
        let publishes = uiObservers > 0
        let dayKey = store.dayKey(for: now)
        let dayChanged = !lastDayKey.isEmpty && dayKey != lastDayKey
        lastDayKey = dayKey
        queue.async { [weak self] in
            if dayChanged {
                store.pruneOldFiles(now: now)
            }
            let sample = YapResourceSample(
                timestamp: reading.timestamp,
                memoryMB: YapProcessResourceSampler.memoryFootprintMB(),
                cpuPercent: YapProcessResourceSampler.cpuPercent(),
                activity: reading.activity,
                thermalState: reading.thermalState,
                batteryLevel: reading.batteryLevel,
                batteryState: reading.batteryState,
                lowPowerMode: reading.lowPowerMode,
                isBackgrounded: reading.isBackgrounded
            )
            store.append(sample)
            guard publishes else { return }
            let summary = YapResourceUsageSummary.compute(from: store.loadTodaySamples(now: now))
            Task { @MainActor [weak self] in
                self?.publish(summary, at: now)
            }
        }
    }

    /// What is read on the main thread for one sample.
    private struct Reading: Sendable {
        var timestamp: Date
        var activity: YapResourceActivityTag
        var thermalState: YapResourceThermalState
        var batteryLevel: Int?
        var batteryState: YapResourceBatteryState
        var lowPowerMode: Bool
        var isBackgrounded: Bool
    }

    private static func batteryState(_ state: UIDevice.BatteryState) -> YapResourceBatteryState {
        switch state {
        case .unplugged: return .unplugged
        case .charging: return .charging
        case .full: return .full
        case .unknown: return .unknown
        @unknown default: return .unknown
        }
    }

    // MARK: The Resource Usage Card

    /// The card came on screen: it gets the day so far now, and every sample from here on.
    func beginUIObserving() {
        uiObservers += 1
        guard uiObservers == 1 else { return }
        refreshSummary()
        capture(.manual)
    }

    /// The card went away. From here on nothing is published, so nothing is redrawn.
    func endUIObserving() {
        uiObservers = max(0, uiObservers - 1)
    }

    private func refreshSummary() {
        let store = self.store
        let now = Date()
        queue.async { [weak self] in
            let summary = YapResourceUsageSummary.compute(from: store.loadTodaySamples(now: now))
            Task { @MainActor [weak self] in
                self?.publish(summary, at: now)
            }
        }
    }

    private func publish(_ next: YapResourceUsageSummary, at date: Date) {
        guard uiObservers > 0 else { return }
        summary = next
        lastUpdated = date
    }

    // MARK: Sending To The Mac

    /// Sends what was measured, a moment from now. Asked for again before then, it is
    /// still sent once.
    private func scheduleFlush(_ reason: YapResourceFlushReason, after delay: TimeInterval) {
        pendingFlush?.cancel()
        pendingFlush = Task { @MainActor [weak self] in
            if delay > 0 {
                try? await Task.sleep(for: .milliseconds(Int(delay * 1000)))
            }
            guard !Task.isCancelled else { return }
            await self?.runFlush(reason)
        }
    }

    private func runFlush(_ reason: YapResourceFlushReason) async {
        lastFlushAt = Date()
        await flush?(reason)
    }
}

/// The few seconds iOS allows after Yap goes to the background, for one upload. Given back
/// the moment the upload is done, and by itself if iOS says the time is up first.
@MainActor
private final class YapResourceBackgroundHold {
    private var identifier: UIBackgroundTaskIdentifier = .invalid

    init(name: String) {
        identifier = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in
            Task { @MainActor [weak self] in
                self?.end()
            }
        }
    }

    func end() {
        guard identifier != .invalid else { return }
        UIApplication.shared.endBackgroundTask(identifier)
        identifier = .invalid
    }
}
