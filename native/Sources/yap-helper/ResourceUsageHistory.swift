import Darwin
import Foundation

// MARK: - Activity Tag

/// Identifies why Yap (and its direct child worker processes) was consuming resources at a sample point.
enum ResourceActivityTag: String, Codable, CaseIterable, Sendable, Hashable {
    case idle
    case dictation
    case ambient
    case meeting
    case mlxLLM
    case imageGen
    case readAloud
    // What only a paired iPhone reports (`PhoneResourceTelemetryStore`). This Mac never tags
    // a sample of its own with one of these.
    case diarization
    case ocr
    case camera
    case sync
    case playback

    var displayName: String {
        switch self {
        case .idle: return "Idle"
        case .dictation: return "Dictation"
        case .ambient: return "Ambient"
        case .meeting: return "Meeting Finalize"
        case .mlxLLM: return "MLX Polish"
        case .imageGen: return "FLUX Cover"
        case .readAloud: return "Read Aloud"
        case .diarization: return "Identifying Speakers"
        case .ocr: return "Reading Text"
        case .camera: return "Camera"
        case .sync: return "Mac Sync"
        case .playback: return "Read Aloud"
        }
    }

    var shortLabel: String {
        switch self {
        case .idle: return "Idle"
        case .dictation: return "Dictation"
        case .ambient: return "Ambient"
        case .meeting: return "Meeting"
        case .mlxLLM: return "MLX"
        case .imageGen: return "FLUX"
        case .readAloud: return "Read Aloud"
        case .diarization: return "Speakers"
        case .ocr: return "OCR"
        case .camera: return "Camera"
        case .sync: return "Sync"
        case .playback: return "Read Aloud"
        }
    }

    /// What the activity is called when it is a paired iPhone's: there a meeting is being
    /// recorded, not finalized, and Ambient is the listening itself.
    var phoneDisplayName: String {
        switch self {
        case .meeting: return "Meeting Recording"
        case .ambient: return "Ambient Listening"
        default: return displayName
        }
    }

    /// Higher priority wins when multiple activities overlap (e.g., FLUX generation during Ambient).
    var priority: Int {
        switch self {
        case .idle: return 0
        case .ambient: return 1
        case .readAloud: return 2
        case .dictation: return 3
        case .mlxLLM: return 4
        case .meeting: return 5
        case .imageGen: return 6
        case .sync: return 1
        case .playback: return 2
        case .camera: return 3
        case .ocr: return 4
        case .diarization: return 6
        }
    }
}

// MARK: - Sample & Summary

/// A single compact resource measurement across Yap (`getpid()`) and its active direct child workers.
struct ResourceSample: Codable, Equatable, Sendable, Identifiable {
    let timestamp: Date
    let memoryMB: Double
    let cpuPercent: Double
    let activity: ResourceActivityTag

    var id: TimeInterval { timestamp.timeIntervalSince1970 }

    /// Whether this sample represents active compute (either an explicit non-idle tag or elevated CPU).
    var isActiveCompute: Bool {
        activity != .idle || cpuPercent >= ResourceUsageSummary.activeCPUThresholdPercent
    }

    private enum CodingKeys: String, CodingKey {
        case t, m, c, a
    }

    init(timestamp: Date, memoryMB: Double, cpuPercent: Double, activity: ResourceActivityTag) {
        self.timestamp = timestamp
        self.memoryMB = max(0, memoryMB.isFinite ? memoryMB : 0)
        self.cpuPercent = max(0, cpuPercent.isFinite ? cpuPercent : 0)
        self.activity = activity
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let epoch = try container.decode(Double.self, forKey: .t)
        let mem = try container.decode(Double.self, forKey: .m)
        let cpu = try container.decode(Double.self, forKey: .c)
        let act = try container.decodeIfPresent(ResourceActivityTag.self, forKey: .a) ?? .idle
        self.init(
            timestamp: Date(timeIntervalSince1970: epoch),
            memoryMB: mem,
            cpuPercent: cpu,
            activity: act
        )
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode((timestamp.timeIntervalSince1970 * 10).rounded() / 10, forKey: .t)
        try container.encode((memoryMB * 10).rounded() / 10, forKey: .m)
        try container.encode((cpuPercent * 10).rounded() / 10, forKey: .c)
        try container.encode(activity, forKey: .a)
    }
}

/// Aggregated statistics for the day (`12:00 AM` local time → `Now`).
struct ResourceUsageSummary: Equatable, Sendable {
    /// CPU % threshold above which an `.idle`-tagged sample still counts toward active compute.
    static let activeCPUThresholdPercent: Double = 12.0
    /// Maximum gap between adjacent samples attributed to active/monitored time (prevents Mac sleep inflation).
    static let maxAttributedGapSeconds: TimeInterval = 60.0

    let sampleCount: Int
    let currentMemoryMB: Double
    let currentCPUPercent: Double
    let currentActivity: ResourceActivityTag
    let peakMemoryMB: Double
    let peakMemoryTimestamp: Date?
    let peakMemoryActivity: ResourceActivityTag?
    let peakCPUPercent: Double
    let idleAverageMemoryMB: Double?
    let activeComputeSeconds: TimeInterval
    let monitoredSeconds: TimeInterval
    let activeComputePercent: Double

    static let empty = ResourceUsageSummary(
        sampleCount: 0,
        currentMemoryMB: 0,
        currentCPUPercent: 0,
        currentActivity: .idle,
        peakMemoryMB: 0,
        peakMemoryTimestamp: nil,
        peakMemoryActivity: nil,
        peakCPUPercent: 0,
        idleAverageMemoryMB: nil,
        activeComputeSeconds: 0,
        monitoredSeconds: 0,
        activeComputePercent: 0
    )

    static func compute(from samples: [ResourceSample]) -> ResourceUsageSummary {
        guard !samples.isEmpty else { return .empty }
        let ordered = samples.sorted { $0.timestamp < $1.timestamp }
        let latest = ordered[ordered.count - 1]

        var peakMem = ordered[0].memoryMB
        var peakMemTime: Date = ordered[0].timestamp
        var peakMemAct: ResourceActivityTag = ordered[0].activity
        var peakCPU = ordered[0].cpuPercent

        var idleMemSum = 0.0
        var idleCount = 0
        var activeSampleCount = 0

        for s in ordered {
            if s.memoryMB > peakMem {
                peakMem = s.memoryMB
                peakMemTime = s.timestamp
                peakMemAct = s.activity
            }
            if s.cpuPercent > peakCPU {
                peakCPU = s.cpuPercent
            }
            if s.activity == .idle && s.cpuPercent < activeCPUThresholdPercent {
                idleMemSum += s.memoryMB
                idleCount += 1
            }
            if s.isActiveCompute {
                activeSampleCount += 1
            }
        }

        var activeSeconds: TimeInterval = 0
        var monitoredSeconds: TimeInterval = 0
        if ordered.count >= 2 {
            for i in 1..<ordered.count {
                let rawDelta = ordered[i].timestamp.timeIntervalSince(ordered[i - 1].timestamp)
                guard rawDelta > 0 else { continue }
                let attributed = min(rawDelta, maxAttributedGapSeconds)
                monitoredSeconds += attributed
                if ordered[i].isActiveCompute {
                    activeSeconds += attributed
                }
            }
        }

        let activePct: Double
        if monitoredSeconds > 0 {
            activePct = min(100, max(0, (activeSeconds / monitoredSeconds) * 100.0))
        } else {
            activePct = min(100, max(0, (Double(activeSampleCount) / Double(ordered.count)) * 100.0))
        }

        let idleAvg: Double? = idleCount > 0 ? (idleMemSum / Double(idleCount)) : nil

        return ResourceUsageSummary(
            sampleCount: ordered.count,
            currentMemoryMB: latest.memoryMB,
            currentCPUPercent: latest.cpuPercent,
            currentActivity: latest.activity,
            peakMemoryMB: peakMem,
            peakMemoryTimestamp: peakMemTime,
            peakMemoryActivity: peakMemAct,
            peakCPUPercent: peakCPU,
            idleAverageMemoryMB: idleAvg,
            activeComputeSeconds: activeSeconds,
            monitoredSeconds: monitoredSeconds,
            activeComputePercent: activePct
        )
    }
}

// MARK: - Formatting Helpers

enum ResourceUsageFormatting {
    static func memory(_ mb: Double) -> String {
        let clamped = max(0, mb.isFinite ? mb : 0)
        if clamped >= 1024 {
            let gb = clamped / 1024.0
            if gb >= 10 {
                return String(format: "%.1f GB", gb)
            }
            return String(format: "%.2f GB", gb)
        }
        return "\(Int(clamped.rounded())) MB"
    }

    static func cpu(_ percent: Double) -> String {
        let clamped = max(0, percent.isFinite ? percent : 0)
        if clamped >= 100 {
            return "\(Int(clamped.rounded()))%"
        }
        if clamped < 0.05 {
            return "0%"
        }
        if clamped < 10 {
            return String(format: "%.1f%%", clamped)
        }
        return "\(Int(clamped.rounded()))%"
    }

    static func activeDuration(_ seconds: TimeInterval) -> String {
        let s = max(0, seconds.isFinite ? seconds : 0)
        if s < 1 { return "0m" }
        if s < 60 { return "\(Int(s.rounded()))s" }
        let totalMinutes = Int((s / 60.0).rounded())
        if totalMinutes < 60 {
            return "\(totalMinutes)m"
        }
        let hours = totalMinutes / 60
        let mins = totalMinutes % 60
        return mins == 0 ? "\(hours)h" : "\(hours)h \(mins)m"
    }

    /// An iPhone's battery in a few words: "3.2%/h · 82%" on battery once a rate is known,
    /// "Charging · 82%" on the charger, the level alone before that, and a dash when the
    /// iPhone has said nothing.
    static func battery(_ extras: PhoneResourceExtras) -> String {
        var parts: [String] = []
        if let drain = extras.batteryDrainPerHour {
            parts.append(drain < 10 ? String(format: "%.1f%%/h", drain) : "\(Int(drain.rounded()))%/h")
        } else if extras.currentBatteryState == .charging {
            parts.append("Charging")
        } else if extras.currentBatteryState == .full {
            parts.append("Full")
        }
        if let level = extras.currentBatteryLevel {
            parts.append("\(level)%")
        }
        return parts.isEmpty ? "—" : parts.joined(separator: " · ")
    }
}

// MARK: - Low-Level Process-Tree Sampler

/// Snapshot of physical memory footprint and cumulative CPU nanoseconds per PID in Yap's process tree.
struct ProcessTreeSnapshot: Equatable, Sendable {
    let timestamp: Date
    let totalMemoryMB: Double
    let cpuNanosByPID: [Int32: UInt64]
    let childPIDs: [Int32]
}

enum ProcessTreeSampler {
    private static let timebase: mach_timebase_info_data_t = {
        var tb = mach_timebase_info_data_t(numer: 1, denom: 1)
        mach_timebase_info(&tb)
        if tb.denom == 0 { tb = mach_timebase_info_data_t(numer: 1, denom: 1) }
        return tb
    }()

    /// Converts Mach absolute time ticks (from `rusage_info_v4`) to nanoseconds without 64-bit overflow.
    static func machTicksToNanos(_ ticks: UInt64, numer: UInt32, denom: UInt32) -> UInt64 {
        guard denom > 0 else { return ticks }
        let n = UInt64(numer)
        let d = UInt64(denom)
        // Split quotient and remainder to avoid overflow for long-lived processes.
        let q = ticks / d
        let r = ticks % d
        return q &* n &+ (r &* n) / d
    }

    /// Lists direct child PIDs of `parentPID` via `proc_listchildpids`.
    static func directChildPIDs(of parentPID: pid_t) -> [pid_t] {
        // Buffer size is in bytes, but both calls return a PID count.
        let estimatedCount = proc_listchildpids(parentPID, nil, 0)
        guard estimatedCount > 0 else { return [] }
        let capacity = max(16, Int(estimatedCount) + 8)
        var buffer = [pid_t](repeating: 0, count: capacity)
        let actualCount = buffer.withUnsafeMutableBytes { rawBuf -> Int32 in
            guard let base = rawBuf.baseAddress else { return 0 }
            return proc_listchildpids(parentPID, base, Int32(rawBuf.count))
        }
        guard actualCount > 0 else { return [] }
        let count = min(capacity, Int(actualCount))
        var seen = Set<pid_t>()
        var result: [pid_t] = []
        result.reserveCapacity(count)
        for i in 0..<count {
            let pid = buffer[i]
            if pid > 0 && pid != parentPID && seen.insert(pid).inserted {
                result.append(pid)
            }
        }
        return result
    }

    /// Reads `rusage_info_v4` (`ri_phys_footprint`, `ri_user_time + ri_system_time`) for `pid`.
    static func readProcessUsage(pid: pid_t) -> (memoryBytes: UInt64, cpuNanos: UInt64)? {
        var info = rusage_info_v4()
        let rc: Int32 = withUnsafeMutablePointer(to: &info) { ptr in
            ptr.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { rusagePtr in
                proc_pid_rusage(pid, RUSAGE_INFO_V4, rusagePtr)
            }
        }
        guard rc == 0 else { return nil }
        let ticks = info.ri_user_time &+ info.ri_system_time
        let nanos = machTicksToNanos(ticks, numer: timebase.numer, denom: timebase.denom)
        return (info.ri_phys_footprint, nanos)
    }

    /// Samples Yap (`getpid()`) and all active direct child worker processes.
    static func captureSnapshot(now: Date = Date(), rootPID: pid_t = getpid()) -> ProcessTreeSnapshot {
        let children = directChildPIDs(of: rootPID)
        var totalBytes: UInt64 = 0
        var cpuMap: [Int32: UInt64] = [:]
        cpuMap.reserveCapacity(children.count + 1)

        if let selfUsage = readProcessUsage(pid: rootPID) {
            totalBytes &+= selfUsage.memoryBytes
            cpuMap[rootPID] = selfUsage.cpuNanos
        }
        for child in children {
            if let childUsage = readProcessUsage(pid: child) {
                totalBytes &+= childUsage.memoryBytes
                cpuMap[child] = childUsage.cpuNanos
            }
        }

        let mb = Double(totalBytes) / (1024.0 * 1024.0)
        return ProcessTreeSnapshot(
            timestamp: now,
            totalMemoryMB: mb,
            cpuNanosByPID: cpuMap,
            childPIDs: children
        )
    }

    /// Pure deterministic CPU % calculation across `Yap` + child PIDs.
    /// Clamps negative deltas (counter resets or PID reuse) safely to `0` and bounds to `0 ... maxPercent`.
    static func computeCPUPercent(
        previousCPUNanosByPID: [Int32: UInt64],
        currentCPUNanosByPID: [Int32: UInt64],
        elapsedSeconds: TimeInterval,
        selfPID: Int32,
        includeNewChildCPU: Bool = true,
        maxPercent: Double = Double(max(1, ProcessInfo.processInfo.activeProcessorCount)) * 100.0
    ) -> Double {
        guard !previousCPUNanosByPID.isEmpty,
              elapsedSeconds.isFinite,
              elapsedSeconds > 0.001
        else { return 0 }

        var deltaNanos: UInt64 = 0
        for (pid, currentNanos) in currentCPUNanosByPID {
            if let previousNanos = previousCPUNanosByPID[pid] {
                if currentNanos >= previousNanos {
                    deltaNanos &+= (currentNanos - previousNanos)
                }
                // Counter reset or PID reuse: safely contribute 0.
            } else if includeNewChildCPU && pid != selfPID {
                // Newly spawned short-lived worker (e.g., yap-mlx, meeting-finalize) since last sample.
                deltaNanos &+= currentNanos
            }
        }

        let cpuSeconds = Double(deltaNanos) / 1_000_000_000.0
        let raw = (cpuSeconds / elapsedSeconds) * 100.0
        guard raw.isFinite, raw >= 0 else { return 0 }
        let cap = max(100.0, maxPercent.isFinite ? maxPercent : 100.0)
        return min(cap, raw)
    }
}

// MARK: - Append-Only Daily JSONL Persistence

/// Manages append-only daily JSONL telemetry files (`YYYY-MM-DD.jsonl`) with 7-day retention.
final class ResourceUsageStore: @unchecked Sendable {
    static let defaultRetentionDays = 7

    let directory: URL
    let calendar: Calendar
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    init(directory: URL = Paths.telemetry, calendar: Calendar = .current) {
        self.directory = directory
        self.calendar = calendar
    }

    /// Returns `YYYY-MM-DD` for `date` in `calendar`'s timezone.
    func dayKey(for date: Date) -> String {
        let comps = calendar.dateComponents([.year, .month, .day], from: date)
        let y = comps.year ?? 1970
        let m = comps.month ?? 1
        let d = comps.day ?? 1
        return String(format: "%04d-%02d-%02d", y, m, d)
    }

    /// Parses a `YYYY-MM-DD` stem back into local start-of-day `Date`.
    func date(fromDayKey key: String) -> Date? {
        let parts = key.split(separator: "-")
        guard parts.count == 3,
              parts[0].count == 4, parts[1].count == 2, parts[2].count == 2,
              let y = Int(parts[0]), let m = Int(parts[1]), let d = Int(parts[2]),
              (1...12).contains(m), (1...31).contains(d)
        else { return nil }
        var comps = DateComponents()
        comps.calendar = calendar
        comps.timeZone = calendar.timeZone
        comps.year = y
        comps.month = m
        comps.day = d
        comps.hour = 0
        comps.minute = 0
        comps.second = 0
        guard let date = calendar.date(from: comps) else { return nil }
        // Verify round-trip so invalid dates like 2026-02-31 are rejected.
        return dayKey(for: date) == key ? date : nil
    }

    func fileURL(for date: Date) -> URL {
        directory.appendingPathComponent("\(dayKey(for: date)).jsonl")
    }

    /// Appends a single sample line to its day's JSONL file.
    func append(_ sample: ResourceSample) {
        let fm = FileManager.default
        try? fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = fileURL(for: sample.timestamp)
        guard var data = try? encoder.encode(sample) else { return }
        data.append(0x0A) // '\n'

        if !fm.fileExists(atPath: url.path) {
            fm.createFile(atPath: url.path, contents: data, attributes: [.posixPermissions: 0o600])
            return
        }
        if let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
        }
    }

    /// Loads today's samples (`12:00 AM` local time through `now`), sorted ascending by timestamp.
    func loadTodaySamples(now: Date = Date()) -> [ResourceSample] {
        let url = fileURL(for: now)
        guard let raw = try? Data(contentsOf: url), !raw.isEmpty else { return [] }
        let startOfDay = calendar.startOfDay(for: now)
        return decodeSamples(from: raw, minTimestamp: startOfDay, maxTimestamp: now)
    }

    /// Decodes JSONL lines, filtering strictly to `[minTimestamp, maxTimestamp]` and skipping corrupt lines.
    func decodeSamples(from data: Data, minTimestamp: Date, maxTimestamp: Date) -> [ResourceSample] {
        guard let text = String(data: data, encoding: .utf8) else { return [] }
        var result: [ResourceSample] = []
        text.enumerateLines { line, _ in
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty,
                  let lineData = trimmed.data(using: .utf8),
                  let sample = try? self.decoder.decode(ResourceSample.self, from: lineData)
            else { return }
            if sample.timestamp >= minTimestamp && sample.timestamp <= maxTimestamp {
                result.append(sample)
            }
        }
        return result.sorted { $0.timestamp < $1.timestamp }
    }

    /// Deletes daily JSONL files strictly older than `retentionDays` days before today's local midnight.
    @discardableResult
    func pruneOldFiles(retentionDays: Int = ResourceUsageStore.defaultRetentionDays, now: Date = Date()) -> Int {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else {
            return 0
        }
        let todayStart = calendar.startOfDay(for: now)
        let clampedRetention = max(1, retentionDays)
        guard let cutoff = calendar.date(byAdding: .day, value: -clampedRetention, to: todayStart) else {
            return 0
        }
        var removed = 0
        for url in items where url.pathExtension == "jsonl" {
            let stem = url.deletingPathExtension().lastPathComponent
            guard let fileDay = date(fromDayKey: stem) else { continue }
            if fileDay < cutoff {
                if (try? fm.removeItem(at: url)) != nil {
                    removed += 1
                }
            }
        }
        return removed
    }

    /// Removes all stored JSONL telemetry files in `directory`.
    func clearAll() {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else {
            return
        }
        for url in items where url.pathExtension == "jsonl" {
            try? fm.removeItem(at: url)
        }
    }
}

// MARK: - Live Background Monitor & Observable Model

/// Lightweight `.utility` telemetry monitor sampling Yap's process tree every 30s and on major bursts.
final class ResourceUsageMonitor: ObservableObject, @unchecked Sendable {
    static let shared = ResourceUsageMonitor()

    static let defaultIntervalSeconds: TimeInterval = 30.0
    static let minBurstCaptureGapSeconds: TimeInterval = 2.0

    @Published private(set) var samples: [ResourceSample] = []
    @Published private(set) var summary: ResourceUsageSummary = .empty
    @Published private(set) var lastUpdated: Date?

    private let store: ResourceUsageStore
    private let queue = DispatchQueue(label: "yap.resource.telemetry", qos: .utility)
    private let activityLock = NSLock()

    // Protected by `activityLock`.
    private var activeActivities: [UUID: ResourceActivityTag] = [:]

    // Accessed only on `queue`.
    private var timer: DispatchSourceTimer?
    private var isStarted = false
    private var previousSnapshot: ProcessTreeSnapshot?
    private var previousSavedSnapshot: ProcessTreeSnapshot?
    private var lastSampledAt: Date?
    private var lastDayKey: String = ""
    private var cachedTodaySamples: [ResourceSample] = []
    private var isPreviewMode = false
    /// Number of visible `ResourceTimelineSection` views actively observing live `@Published` updates.
    /// When `0`, background telemetry still writes JSONL on `queue` with zero main-thread SwiftUI redraws.
    private var uiObserverCount: Int = 0

    /// Marks Settings → Resources as visible on screen and publishes the latest samples immediately.
    func beginUIObserving() {
        queue.async { [weak self] in
            guard let self, !self.isPreviewMode else { return }
            self.uiObserverCount += 1
            if self.uiObserverCount == 1 {
                self.publishOnMain(samples: self.cachedTodaySamples, now: Date(), force: true)
            }
        }
    }

    /// Marks Settings → Resources as hidden/occluded so background 30 s sampling causes zero UI redraws.
    func endUIObserving() {
        queue.async { [weak self] in
            guard let self, !self.isPreviewMode else { return }
            self.uiObserverCount = max(0, self.uiObserverCount - 1)
        }
    }

    init(store: ResourceUsageStore = ResourceUsageStore()) {
        self.store = store
    }

    /// Starts periodic 30s background sampling, loads today's persisted JSONL, and prunes files >7 days old.
    func start(intervalSeconds: TimeInterval = ResourceUsageMonitor.defaultIntervalSeconds) {
        queue.async { [weak self] in
            guard let self, !self.isStarted, !self.isPreviewMode else { return }
            self.isStarted = true
            let now = Date()
            self.store.pruneOldFiles(now: now)
            self.lastDayKey = self.store.dayKey(for: now)
            let loaded = self.store.loadTodaySamples(now: now)
            self.cachedTodaySamples = loaded
            self.publishOnMain(samples: loaded, now: now)

            // Capture an immediate baseline sample so Settings has live data immediately on launch.
            self.captureOnQueue(now: now, activityOverride: nil, persist: true)

            let interval = max(5.0, intervalSeconds)
            let t = DispatchSource.makeTimerSource(queue: self.queue)
            t.schedule(
                deadline: .now() + interval,
                repeating: interval,
                leeway: .seconds(2)
            )
            t.setEventHandler { [weak self] in
                self?.captureOnQueue(now: Date(), activityOverride: nil, persist: true)
            }
            self.timer = t
            t.resume()
        }
    }

    /// Stops periodic sampling cleanly (e.g. on app termination).
    func stop() {
        queue.async { [weak self] in
            guard let self else { return }
            self.timer?.cancel()
            self.timer = nil
            self.isStarted = false
        }
    }

    /// Marks the start of a compute burst (e.g. FLUX Cover, Meeting Finalize, MLX Polish) and returns a token
    /// to pass to `endActivity(_:)`. Also schedules a lightweight burst capture.
    @discardableResult
    func beginActivity(_ tag: ResourceActivityTag, capturePeak: Bool = true) -> UUID {
        let token = UUID()
        activityLock.lock()
        activeActivities[token] = tag
        activityLock.unlock()

        if capturePeak && tag != .idle {
            captureBurstIfReady(tag: tag)
        }
        return token
    }

    /// Ends a previously started compute burst, capturing a final peak sample before clearing the tag.
    func endActivity(_ token: UUID, capturePeak: Bool = false) {
        activityLock.lock()
        let tag = activeActivities.removeValue(forKey: token)
        activityLock.unlock()

        if capturePeak, let tag, tag != .idle {
            captureBurstIfReady(tag: tag)
        }
    }

    /// Captures an immediate peak sample for a major burst (throttled to at most once every 2s).
    func recordBurst(_ tag: ResourceActivityTag) {
        captureBurstIfReady(tag: tag)
    }

    /// Triggers an on-demand sample (e.g., while Settings → Resources is visible to keep `Current` fresh).
    func sampleNow(persist: Bool = false) {
        queue.async { [weak self] in
            guard let self, !self.isPreviewMode else { return }
            self.captureOnQueue(now: Date(), activityOverride: nil, persist: persist)
        }
    }

    /// Clears stored telemetry files and resets today's timeline cleanly.
    func clearHistory() {
        queue.async { [weak self] in
            guard let self else { return }
            self.store.clearAll()
            self.cachedTodaySamples = []
            self.previousSnapshot = nil
            self.previousSavedSnapshot = nil
            self.lastSampledAt = nil
            self.publishOnMain(samples: [], now: Date(), force: true)
        }
    }

    /// Highest-priority currently active tag (falls back to `.idle`).
    var currentActivityTag: ResourceActivityTag {
        activityLock.lock()
        defer { activityLock.unlock() }
        return activeActivities.values.max(by: { $0.priority < $1.priority }) ?? .idle
    }

    /// Test/preview helper: injects deterministic samples without touching disk or spawning timers.
    @MainActor
    func setPreviewSamples(_ previewSamples: [ResourceSample], now: Date = Date()) {
        isPreviewMode = true
        let ordered = previewSamples.sorted { $0.timestamp < $1.timestamp }
        self.samples = ordered
        self.summary = ResourceUsageSummary.compute(from: ordered)
        self.lastUpdated = now
    }

    /// Builds a standalone preview instance populated with deterministic samples.
    @MainActor
    static func preview(samples: [ResourceSample], now: Date = Date()) -> ResourceUsageMonitor {
        let monitor = ResourceUsageMonitor()
        monitor.setPreviewSamples(samples, now: now)
        return monitor
    }

    // MARK: - Private Sampling Loop

    private func captureBurstIfReady(tag: ResourceActivityTag) {
        queue.async { [weak self] in
            guard let self, self.isStarted, !self.isPreviewMode else { return }
            let now = Date()
            if let last = self.lastSampledAt,
               now.timeIntervalSince(last) < Self.minBurstCaptureGapSeconds
            {
                return
            }
            self.captureOnQueue(now: now, activityOverride: tag, persist: true)
        }
    }

    private func captureOnQueue(now: Date, activityOverride: ResourceActivityTag?, persist: Bool) {
        let todayKey = store.dayKey(for: now)
        if !lastDayKey.isEmpty && todayKey != lastDayKey {
            // Crossed local midnight: prune old files and start a fresh day timeline.
            store.pruneOldFiles(now: now)
            cachedTodaySamples = store.loadTodaySamples(now: now)
            lastDayKey = todayKey
        } else if lastDayKey.isEmpty {
            lastDayKey = todayKey
        }

        let rootPID = getpid()
        let snapshot = ProcessTreeSampler.captureSnapshot(now: now, rootPID: rootPID)
        let cpuPct: Double
        if let prev = persist ? previousSavedSnapshot : previousSnapshot {
            let elapsed = now.timeIntervalSince(prev.timestamp)
            cpuPct = ProcessTreeSampler.computeCPUPercent(
                previousCPUNanosByPID: prev.cpuNanosByPID,
                currentCPUNanosByPID: snapshot.cpuNanosByPID,
                elapsedSeconds: elapsed,
                selfPID: rootPID
            )
        } else {
            cpuPct = 0
        }
        previousSnapshot = snapshot
        if persist { previousSavedSnapshot = snapshot }

        let activeTag = activityOverride ?? currentActivityTag
        let sample = ResourceSample(
            timestamp: now,
            memoryMB: snapshot.totalMemoryMB,
            cpuPercent: cpuPct,
            activity: activeTag
        )

        if persist {
            lastSampledAt = now
            store.append(sample)
            cachedTodaySamples.append(sample)
            publishOnMain(samples: cachedTodaySamples, now: now)
        } else {
            // Live refresh while Settings is open: update the UI with the fresh live point without
            // bloating disk JSONL between 30s ticks; replace trailing live-only sample if needed.
            var viewSamples = cachedTodaySamples
            viewSamples.append(sample)
            publishOnMain(samples: viewSamples, now: now)
        }
    }

    private func publishOnMain(samples: [ResourceSample], now: Date, force: Bool = false) {
        guard force || uiObserverCount > 0 else { return }
        let summary = ResourceUsageSummary.compute(from: samples)
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.isPreviewMode else { return }
            self.samples = samples
            self.summary = summary
            self.lastUpdated = now
        }
    }
}

// MARK: - iPhone Resource Telemetry (synced from a paired iPhone)

/// `ProcessInfo.ThermalState` on the iPhone, by its number.
enum PhoneResourceThermalState: Int, Codable, Sendable, Comparable, CaseIterable {
    case nominal = 0
    case fair = 1
    case serious = 2
    case critical = 3

    static func < (lhs: PhoneResourceThermalState, rhs: PhoneResourceThermalState) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    var displayName: String {
        switch self {
        case .nominal: return "Nominal"
        case .fair: return "Fair"
        case .serious: return "Serious"
        case .critical: return "Critical"
        }
    }
}

enum PhoneResourceBatteryState: String, Codable, Sendable, CaseIterable {
    case unknown
    case unplugged
    case charging
    case full
}

/// One measurement of Yap on a paired iPhone, as that iPhone took it.
///
/// A line of `telemetry/iphone/<deviceId>/resources-yyyy-MM-dd.jsonl`. `t`, `m`, `c` and `a`
/// mean what they mean in this Mac's own files. The rest only an iPhone has: `th` thermal
/// state (0 nominal to 3 critical), `bl` battery level (0 to 100), `bs` battery state, `lp`
/// Low Power Mode, `bg` Yap in the background. Each of those is left out when not known.
struct PhoneResourceSample: Codable, Equatable, Sendable, Identifiable {
    /// Nothing an iPhone sends is from before this: 2020-01-01.
    static let earliestEpoch: TimeInterval = 1_577_836_800
    /// An iPhone's clock may run this far ahead of this Mac's.
    static let maxClockSkewSeconds: TimeInterval = 10 * 60
    /// More memory than any iPhone has.
    static let maxMemoryMB: Double = 64 * 1024
    /// More CPU than any iPhone has cores for.
    static let maxCPUPercent: Double = 6_400

    let timestamp: Date
    let memoryMB: Double
    let cpuPercent: Double
    let activity: ResourceActivityTag
    let thermalState: PhoneResourceThermalState?
    let batteryLevel: Int?
    let batteryState: PhoneResourceBatteryState?
    let lowPowerMode: Bool?
    let isBackgrounded: Bool?

    var id: TimeInterval { timestamp.timeIntervalSince1970 }

    /// The sample's time in tenths of a second, as finely as it is written. Two samples of
    /// one iPhone with the same value are the same sample.
    var tenths: Int64 { Self.tenths(timestamp.timeIntervalSince1970) }

    static func tenths(_ epoch: TimeInterval) -> Int64 {
        let scaled = (epoch * 10).rounded()
        guard scaled.isFinite, abs(scaled) < 9e17 else { return 0 }
        return Int64(scaled)
    }

    /// The part this Mac's own timeline draws.
    var resourceSample: ResourceSample {
        ResourceSample(timestamp: timestamp, memoryMB: memoryMB, cpuPercent: cpuPercent, activity: activity)
    }

    private enum CodingKeys: String, CodingKey {
        case t, m, c, a, th, bl, bs, lp, bg
    }

    init(
        timestamp: Date, memoryMB: Double, cpuPercent: Double, activity: ResourceActivityTag,
        thermalState: PhoneResourceThermalState? = nil, batteryLevel: Int? = nil,
        batteryState: PhoneResourceBatteryState? = nil, lowPowerMode: Bool? = nil, isBackgrounded: Bool? = nil
    ) {
        self.timestamp = timestamp
        self.memoryMB = memoryMB
        self.cpuPercent = cpuPercent
        self.activity = activity
        self.thermalState = thermalState
        self.batteryLevel = batteryLevel
        self.batteryState = batteryState
        self.lowPowerMode = lowPowerMode
        self.isBackgrounded = isBackgrounded
    }

    /// A sample as it came over the network, or nil when it cannot be one: a number that is
    /// not finite, memory or CPU below zero or beyond any iPhone, a time before 2020, well
    /// ahead of `now`, or older than this Mac keeps. What is merely unknown (an activity a
    /// later build names, a thermal state out of range) is not a reason to lose the numbers.
    init?(
        epoch: Double?, memoryMB: Double?, cpuPercent: Double?, activity: String?, thermalState: Int?,
        batteryLevel: Int?, batteryState: String?, lowPowerMode: Bool?, isBackgrounded: Bool?,
        now: Date, retentionDays: Int = PhoneResourceTelemetryStore.defaultRetentionDays
    ) {
        guard let epoch, let memoryMB, let cpuPercent,
              epoch.isFinite, memoryMB.isFinite, cpuPercent.isFinite,
              memoryMB >= 0, memoryMB <= Self.maxMemoryMB,
              cpuPercent >= 0, cpuPercent <= Self.maxCPUPercent,
              epoch >= Self.earliestEpoch,
              epoch <= now.timeIntervalSince1970 + Self.maxClockSkewSeconds,
              epoch >= now.timeIntervalSince1970 - TimeInterval(max(1, retentionDays) + 1) * 86_400
        else { return nil }
        self.init(
            timestamp: Date(timeIntervalSince1970: Double(Self.tenths(epoch)) / 10),
            memoryMB: (memoryMB * 10).rounded() / 10,
            cpuPercent: (cpuPercent * 10).rounded() / 10,
            activity: activity.flatMap(ResourceActivityTag.init(rawValue:)) ?? .idle,
            thermalState: thermalState.flatMap(PhoneResourceThermalState.init(rawValue:)),
            batteryLevel: batteryLevel.flatMap { (0...100).contains($0) ? $0 : nil },
            batteryState: batteryState.flatMap(PhoneResourceBatteryState.init(rawValue:)),
            lowPowerMode: lowPowerMode,
            isBackgrounded: isBackgrounded)
    }

    /// A line of a file this Mac wrote. Held to the same numbers as one from the network,
    /// apart from its age, so a line somebody edited cannot put a NaN on the timeline.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let epoch = try c.decode(Double.self, forKey: .t)
        let memory = try c.decode(Double.self, forKey: .m)
        let cpu = try c.decode(Double.self, forKey: .c)
        guard epoch.isFinite, epoch >= Self.earliestEpoch, memory.isFinite, memory >= 0, cpu.isFinite, cpu >= 0 else {
            throw DecodingError.dataCorruptedError(forKey: .t, in: c, debugDescription: "Not a sample")
        }
        self.init(
            timestamp: Date(timeIntervalSince1970: epoch),
            memoryMB: memory,
            cpuPercent: cpu,
            activity: ((try? c.decodeIfPresent(String.self, forKey: .a)) ?? nil)
                .flatMap(ResourceActivityTag.init(rawValue:)) ?? .idle,
            thermalState: ((try? c.decodeIfPresent(Int.self, forKey: .th)) ?? nil)
                .flatMap(PhoneResourceThermalState.init(rawValue:)),
            batteryLevel: ((try? c.decodeIfPresent(Int.self, forKey: .bl)) ?? nil)
                .flatMap { (0...100).contains($0) ? $0 : nil },
            batteryState: ((try? c.decodeIfPresent(String.self, forKey: .bs)) ?? nil)
                .flatMap(PhoneResourceBatteryState.init(rawValue:)),
            lowPowerMode: (try? c.decodeIfPresent(Bool.self, forKey: .lp)) ?? nil,
            isBackgrounded: (try? c.decodeIfPresent(Bool.self, forKey: .bg)) ?? nil)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(Double(tenths) / 10, forKey: .t)
        try c.encode((memoryMB * 10).rounded() / 10, forKey: .m)
        try c.encode((cpuPercent * 10).rounded() / 10, forKey: .c)
        try c.encode(activity, forKey: .a)
        try c.encodeIfPresent(thermalState, forKey: .th)
        try c.encodeIfPresent(batteryLevel, forKey: .bl)
        try c.encodeIfPresent(batteryState, forKey: .bs)
        try c.encodeIfPresent(lowPowerMode, forKey: .lp)
        try c.encodeIfPresent(isBackgrounded, forKey: .bg)
    }
}

/// `device.json` next to an iPhone's samples: which iPhone they are from, which Yap and iOS
/// took them, and when it last sent some.
///
/// What the iPhone is called is not here and is never written beside the samples: that is
/// its owner's name as often as not ("Raj’s iPhone"), and this folder is measurements.
/// Settings → Resources names an iPhone from this Mac's list of paired iPhones instead
/// (`PhoneResourceTelemetryMonitor.displayName`).
struct PhoneResourceDeviceInfo: Codable, Equatable, Identifiable, Sendable {
    var deviceId: String
    var appVersion: String
    var osVersion: String
    var lastReceivedAt: Date

    var id: String { deviceId }
}

/// What only an iPhone's samples say: how warm it got and what its battery did.
struct PhoneResourceExtras: Equatable, Sendable {
    /// Two battery readings further apart than this say nothing about what was used: the
    /// iPhone was asleep, or Yap was not running.
    static let maxBatteryGapSeconds: TimeInterval = 120
    /// Less time on battery than this is too little to work a rate out from.
    static let minBatteryObservedSeconds: TimeInterval = 300

    let peakThermalState: PhoneResourceThermalState?
    let currentThermalState: PhoneResourceThermalState?
    /// Percent of battery an hour while on battery and being sampled: the whole iPhone's,
    /// not Yap's alone. Nil until five minutes of that have been seen.
    let batteryDrainPerHour: Double?
    let currentBatteryLevel: Int?
    let currentBatteryState: PhoneResourceBatteryState?
    let lowPowerMode: Bool?

    static let empty = PhoneResourceExtras(
        peakThermalState: nil, currentThermalState: nil, batteryDrainPerHour: nil, currentBatteryLevel: nil,
        currentBatteryState: nil, lowPowerMode: nil)

    static func compute(from samples: [PhoneResourceSample]) -> PhoneResourceExtras {
        guard !samples.isEmpty else { return .empty }
        let ordered = samples.sorted { $0.timestamp < $1.timestamp }
        var peakThermal: PhoneResourceThermalState?
        var currentThermal: PhoneResourceThermalState?
        var level: Int?
        var battery: PhoneResourceBatteryState?
        var lowPower: Bool?
        for sample in ordered {
            if let thermal = sample.thermalState {
                peakThermal = max(peakThermal ?? thermal, thermal)
                currentThermal = thermal
            }
            if let value = sample.batteryLevel { level = value }
            if let value = sample.batteryState { battery = value }
            if let value = sample.lowPowerMode { lowPower = value }
        }
        var drained = 0.0
        var onBatterySeconds: TimeInterval = 0
        for index in ordered.indices.dropFirst() {
            let previous = ordered[index - 1]
            let sample = ordered[index]
            let delta = sample.timestamp.timeIntervalSince(previous.timestamp)
            // Only between two readings on battery, close enough together that Yap ran the
            // whole time. Time on the charger and time asleep count as neither.
            guard delta > 0, delta <= maxBatteryGapSeconds,
                  previous.batteryState == .unplugged, sample.batteryState == .unplugged,
                  let before = previous.batteryLevel, let after = sample.batteryLevel
            else { continue }
            onBatterySeconds += delta
            drained += Double(before - after)
        }
        var drainPerHour: Double?
        if onBatterySeconds >= minBatteryObservedSeconds {
            drainPerHour = max(0, drained) / (onBatterySeconds / 3600)
        }
        return PhoneResourceExtras(
            peakThermalState: peakThermal, currentThermalState: currentThermal, batteryDrainPerHour: drainPerHour,
            currentBatteryLevel: level, currentBatteryState: battery, lowPowerMode: lowPower)
    }
}

/// Resource samples paired iPhones sent to `POST /v1/telemetry`, kept as
/// `~/Library/Application Support/yap/telemetry/iphone/<deviceId>/resources-yyyy-MM-dd.jsonl`
/// with a `device.json` beside them. A week of days is kept for each iPhone.
///
/// - A device identifier names a folder, so only letters, digits and hyphens get to be one.
/// - A sample already on file (the same tenth of a second) is not written again, so an
///   iPhone that sends a batch twice leaves one copy.
/// - New lines of a day go in with one `write` on an append-only descriptor: all of them or
///   none, never through a symlink, in a file that is private from the moment it exists.
/// - Under XCTest it refuses to read or write the real support folder.
final class PhoneResourceTelemetryStore: @unchecked Sendable {
    static let defaultRetentionDays = 7
    static let filePrefix = "resources-"
    static let deviceFileName = "device.json"
    /// A day's file never grows past this. Sampled every 10 seconds round the clock, a day
    /// is about 0.7 MB.
    static let maxDayFileBytes = 4 * 1024 * 1024
    static let maxDeviceIDLength = 64

    static var defaultRoot: URL {
        Paths.telemetry.appendingPathComponent("iphone", isDirectory: true)
    }

    struct IngestResult: Equatable, Sendable {
        /// Samples this Mac now holds: the new ones and the ones it already had.
        var accepted: Int
        /// Lines actually added.
        var stored: Int
    }

    let root: URL
    let calendar: Calendar
    private let underTest: Bool
    private let lock = NSLock()
    private let decoder = JSONDecoder()
    private let encoder = JSONEncoder()

    init(
        root: URL = PhoneResourceTelemetryStore.defaultRoot, calendar: Calendar = .current,
        underTest: Bool = TestDataGuard.isRunningUnderXCTest
    ) {
        self.root = root
        self.calendar = calendar
        self.underTest = underTest
    }

    /// True for a store a test made without a folder of its own: it would be reading and
    /// writing this Mac's real telemetry, and does neither.
    var refusesStorage: Bool {
        TestDataGuard.refusesToTouch(root, underTest: underTest)
    }

    /// `raw` as a folder name, or nil when it cannot safely be one: 1 to 64 letters, digits
    /// and hyphens, starting with a letter or digit. No dot, slash or space ever gets through,
    /// so nothing an iPhone calls itself can reach outside `telemetry/iphone`. Uppercase, as
    /// `UUID().uuidString` writes it, so one iPhone is one folder whatever the file system.
    static func safeDeviceID(_ raw: String) -> String? {
        let bytes = Array(raw.utf8)
        guard !bytes.isEmpty, bytes.count <= maxDeviceIDLength, bytes[0] != 0x2D else { return nil }
        for byte in bytes {
            let isDigit = byte >= 0x30 && byte <= 0x39
            let isLetter = (byte >= 0x41 && byte <= 0x5A) || (byte >= 0x61 && byte <= 0x7A)
            guard isDigit || isLetter || byte == 0x2D else { return nil }
        }
        return raw.uppercased()
    }

    func directory(forDevice deviceId: String) -> URL? {
        Self.safeDeviceID(deviceId).map { root.appendingPathComponent($0, isDirectory: true) }
    }

    // MARK: Days

    func dayKey(for date: Date) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 1970, parts.month ?? 1, parts.day ?? 1)
    }

    func fileURL(deviceId: String, day: Date) -> URL? {
        directory(forDevice: deviceId)?.appendingPathComponent("\(Self.filePrefix)\(dayKey(for: day)).jsonl")
    }

    /// The start of the day a file is for, or nil when its name is not a day file's.
    private func day(ofFile url: URL) -> Date? {
        guard url.pathExtension == "jsonl" else { return nil }
        let stem = url.deletingPathExtension().lastPathComponent
        guard stem.hasPrefix(Self.filePrefix) else { return nil }
        let key = String(stem.dropFirst(Self.filePrefix.count))
        guard PhoneSyncMedia.isDateKey(key) else { return nil }
        var components = DateComponents()
        components.calendar = calendar
        components.timeZone = calendar.timeZone
        components.year = Int(key.prefix(4))
        components.month = Int(key.dropFirst(5).prefix(2))
        components.day = Int(key.suffix(2))
        return calendar.date(from: components)
    }

    // MARK: Writing

    /// Keeps `samples` from `device` and notes when they came. Nil when nothing could be
    /// kept at all: an unsafe identifier, a folder that is not this store's own, a disk that
    /// would not take the write. The iPhone is then told so, and sends them again later.
    func ingest(_ samples: [PhoneResourceSample], from device: PhoneResourceDeviceInfo, now: Date = Date()) -> IngestResult? {
        guard !refusesStorage, let directory = directory(forDevice: device.deviceId) else { return nil }
        lock.lock()
        defer { lock.unlock() }
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        } catch {
            return nil
        }
        // A folder somebody replaced with a link to somewhere else is not written through.
        let resolvedRoot = root.standardizedFileURL.resolvingSymlinksInPath().path
        let resolved = directory.standardizedFileURL.resolvingSymlinksInPath().path
        guard resolved.hasPrefix(resolvedRoot + "/") else { return nil }

        var byDay: [String: [PhoneResourceSample]] = [:]
        for sample in samples {
            byDay[dayKey(for: sample.timestamp), default: []].append(sample)
        }
        var result = IngestResult(accepted: 0, stored: 0)
        for (key, daySamples) in byDay.sorted(by: { $0.key < $1.key }) {
            let url = directory.appendingPathComponent("\(Self.filePrefix)\(key).jsonl")
            let existing = (try? Data(contentsOf: url)) ?? Data()
            var seen = tenthsOnFile(existing)
            var lines = Data()
            // A file that was cut off mid-line gets its line ended first.
            if let last = existing.last, last != 0x0A { lines.append(0x0A) }
            var added = 0
            var held = 0
            for sample in daySamples.sorted(by: { $0.timestamp < $1.timestamp }) {
                guard seen.insert(sample.tenths).inserted else {
                    held += 1
                    continue
                }
                guard var line = try? encoder.encode(sample) else { continue }
                line.append(0x0A)
                // A full day's file takes no more: what is over is dropped, not an error.
                guard existing.count + lines.count + line.count <= Self.maxDayFileBytes else { break }
                lines.append(line)
                added += 1
            }
            if added > 0 {
                guard Self.append(lines, to: url) else { return nil }
            }
            result.stored += added
            result.accepted += added + held
        }

        var info = device
        info.deviceId = directory.lastPathComponent
        info.lastReceivedAt = now
        writeDeviceInfo(info, in: directory)
        pruneLocked(directory: directory, now: now)
        return result
    }

    /// The tenths of a second already in a day's file.
    private func tenthsOnFile(_ data: Data) -> Set<Int64> {
        struct Stamp: Decodable {
            var t: Double
        }
        var seen = Set<Int64>()
        for line in data.split(separator: 0x0A, omittingEmptySubsequences: true) {
            guard let stamp = try? decoder.decode(Stamp.self, from: Data(line)) else { continue }
            seen.insert(PhoneResourceSample.tenths(stamp.t))
        }
        return seen
    }

    /// One `write` on an append-only descriptor: all of `data` or none of it. Never through
    /// a symlink, and private from the moment the file exists.
    private static func append(_ data: Data, to url: URL) -> Bool {
        let descriptor = open(url.path, O_WRONLY | O_APPEND | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { return false }
        defer { close(descriptor) }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG, fchmod(descriptor, 0o600) == 0 else {
            return false
        }
        let written = data.withUnsafeBytes { write(descriptor, $0.baseAddress, $0.count) }
        return written == data.count
    }

    private func writeDeviceInfo(_ info: PhoneResourceDeviceInfo, in directory: URL) {
        let writer = JSONEncoder()
        writer.outputFormatting = [.prettyPrinted, .sortedKeys]
        writer.dateEncodingStrategy = .iso8601
        guard let data = try? writer.encode(info) else { return }
        PhoneSyncFiles.writePrivate(data, to: directory.appendingPathComponent(Self.deviceFileName))
    }

    // MARK: Reading

    /// The iPhones that have sent samples, the one heard from last first.
    func devices() -> [PhoneResourceDeviceInfo] {
        guard !refusesStorage else { return [] }
        lock.lock()
        defer { lock.unlock() }
        return deviceDirectories().compactMap(readDeviceInfo).sorted { $0.lastReceivedAt > $1.lastReceivedAt }
    }

    func deviceInfo(deviceId: String) -> PhoneResourceDeviceInfo? {
        guard !refusesStorage, let directory = directory(forDevice: deviceId) else { return nil }
        lock.lock()
        defer { lock.unlock() }
        return readDeviceInfo(in: directory)
    }

    private func deviceDirectories() -> [URL] {
        let items = (try? FileManager.default.contentsOfDirectory(
            at: root, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? []
        return items.filter { url in
            Self.safeDeviceID(url.lastPathComponent) == url.lastPathComponent
                && (try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]))
                    .map { $0.isDirectory == true && $0.isSymbolicLink != true } == true
        }
    }

    private func readDeviceInfo(in directory: URL) -> PhoneResourceDeviceInfo? {
        let url = directory.appendingPathComponent(Self.deviceFileName)
        guard let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize, size <= 16 * 1024,
              let data = try? Data(contentsOf: url)
        else { return nil }
        let reader = JSONDecoder()
        reader.dateDecodingStrategy = .iso8601
        guard var info = try? reader.decode(PhoneResourceDeviceInfo.self, from: data) else { return nil }
        // The folder says which iPhone this is, whatever the file inside it claims.
        info.deviceId = directory.lastPathComponent
        return info
    }

    /// One iPhone's samples of the day `now` is in, oldest first. A line that is not a
    /// sample is skipped.
    func loadTodaySamples(deviceId: String, now: Date = Date()) -> [PhoneResourceSample] {
        let start = calendar.startOfDay(for: now)
        let latest = now.addingTimeInterval(PhoneResourceSample.maxClockSkewSeconds)
        return loadSamples(deviceId: deviceId, day: now).filter { $0.timestamp >= start && $0.timestamp <= latest }
    }

    /// One iPhone's samples in the file of the day `day` is in, oldest first.
    func loadSamples(deviceId: String, day: Date) -> [PhoneResourceSample] {
        guard !refusesStorage, let url = fileURL(deviceId: deviceId, day: day) else { return [] }
        lock.lock()
        defer { lock.unlock() }
        guard let data = try? Data(contentsOf: url), !data.isEmpty else { return [] }
        var samples: [PhoneResourceSample] = []
        var seen = Set<Int64>()
        for line in data.split(separator: 0x0A, omittingEmptySubsequences: true) {
            guard let sample = try? decoder.decode(PhoneResourceSample.self, from: Data(line)),
                  seen.insert(sample.tenths).inserted
            else { continue }
            samples.append(sample)
        }
        return samples.sorted { $0.timestamp < $1.timestamp }
    }

    // MARK: Retention

    /// Deletes every iPhone's day files from more than `retentionDays` days before today,
    /// and the folder of an iPhone that has nothing left and has not been heard from since.
    /// Returns how many day files went.
    @discardableResult
    func pruneOldFiles(retentionDays: Int = PhoneResourceTelemetryStore.defaultRetentionDays, now: Date = Date()) -> Int {
        guard !refusesStorage else { return 0 }
        lock.lock()
        defer { lock.unlock() }
        var removed = 0
        for directory in deviceDirectories() {
            removed += pruneLocked(directory: directory, retentionDays: retentionDays, now: now)
        }
        return removed
    }

    @discardableResult
    private func pruneLocked(
        directory: URL, retentionDays: Int = PhoneResourceTelemetryStore.defaultRetentionDays, now: Date
    ) -> Int {
        let fm = FileManager.default
        let today = calendar.startOfDay(for: now)
        guard let cutoff = calendar.date(byAdding: .day, value: -max(1, retentionDays), to: today) else { return 0 }
        let items = (try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        var removed = 0
        var kept = 0
        for url in items {
            guard let fileDay = day(ofFile: url) else { continue }
            if fileDay < cutoff, (try? fm.removeItem(at: url)) != nil {
                removed += 1
            } else {
                kept += 1
            }
        }
        if kept == 0, let info = readDeviceInfo(in: directory), info.lastReceivedAt < cutoff {
            try? fm.removeItem(at: directory)
        }
        return removed
    }

    /// Deletes one iPhone's samples. `device.json` stays, so Settings still lists the iPhone
    /// and what it sends next has somewhere to go.
    func clear(deviceId: String) {
        guard !refusesStorage, let directory = directory(forDevice: deviceId) else { return }
        lock.lock()
        defer { lock.unlock() }
        let items = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        for url in items where day(ofFile: url) != nil {
            try? FileManager.default.removeItem(at: url)
        }
    }
}

/// One paired iPhone's day, ready for Settings → Resources to draw.
struct PhoneResourceTimeline: Equatable, Identifiable, Sendable {
    var device: PhoneResourceDeviceInfo
    var samples: [ResourceSample]
    var summary: ResourceUsageSummary
    var extras: PhoneResourceExtras

    var id: String { device.deviceId }

    init(device: PhoneResourceDeviceInfo, samples: [PhoneResourceSample]) {
        let ordered = samples.sorted { $0.timestamp < $1.timestamp }
        self.device = device
        self.samples = ordered.map(\.resourceSample)
        self.summary = ResourceUsageSummary.compute(from: self.samples)
        self.extras = PhoneResourceExtras.compute(from: ordered)
    }
}

/// What Settings → Resources knows of the paired iPhones. It reads the files when the page
/// comes on screen and again when an iPhone sends more while the page is showing; with the
/// page closed, telemetry arriving costs it nothing beyond remembering that it did.
final class PhoneResourceTelemetryMonitor: ObservableObject, @unchecked Sendable {
    static let shared = PhoneResourceTelemetryMonitor()

    /// What an iPhone is called once it is no longer paired with this Mac.
    static let unpairedName = "iPhone"

    /// Every iPhone that has sent samples, the one heard from last first. Empty until one has.
    @Published private(set) var timelines: [PhoneResourceTimeline] = []
    /// What each paired iPhone is called, by the folder its samples are in. Taken from this
    /// Mac's list of paired iPhones and held in memory only: no name is kept with the samples.
    @Published private(set) var pairedNames: [String: String] = [:]

    private let store: PhoneResourceTelemetryStore
    private let queue = DispatchQueue(label: "yap.resource.telemetry.iphone", qos: .utility)

    // Accessed only on `queue`.
    private var uiObserverCount = 0
    private var isPreviewMode = false
    private var didPrune = false

    init(store: PhoneResourceTelemetryStore = PhoneResourceTelemetryStore()) {
        self.store = store
    }

    /// The iPhones paired with this Mac right now, as iPhone Sync lists them. Main thread.
    func setPairedPhones(_ devices: [PhoneSyncDevice]) {
        setPairedNames(Self.names(of: devices))
    }

    /// As above, from names already worked out with `names(of:)`. Main thread.
    func setPairedNames(_ names: [String: String]) {
        guard names != pairedNames else { return }
        pairedNames = names
    }

    /// What each of `devices` is called, by the folder its samples go in.
    static func names(of devices: [PhoneSyncDevice]) -> [String: String] {
        var names: [String: String] = [:]
        for device in devices {
            guard let folder = PhoneResourceTelemetryStore.safeDeviceID(device.deviceId) else { continue }
            let name = PhoneSyncText.clean(device.deviceName, limit: PhoneSyncLimits.deviceName)
            if !name.isEmpty { names[folder] = name }
        }
        return names
    }

    /// What to call the iPhone whose samples are in `deviceId`: the name it is paired
    /// under, or just "iPhone" once it is not paired with this Mac any more.
    func displayName(forDevice deviceId: String) -> String {
        pairedNames[deviceId] ?? Self.unpairedName
    }

    /// Settings → Resources came on screen.
    func beginUIObserving() {
        queue.async { [weak self] in
            guard let self, !self.isPreviewMode else { return }
            self.uiObserverCount += 1
            self.reloadOnQueue()
        }
    }

    func endUIObserving() {
        queue.async { [weak self] in
            guard let self, !self.isPreviewMode else { return }
            self.uiObserverCount = max(0, self.uiObserverCount - 1)
        }
    }

    /// A paired iPhone just sent samples. Any thread.
    func telemetryArrived() {
        queue.async { [weak self] in
            guard let self, !self.isPreviewMode, self.uiObserverCount > 0 else { return }
            self.reloadOnQueue()
        }
    }

    /// Reads the files again now, whether or not the page is showing.
    func reload() {
        queue.async { [weak self] in
            guard let self, !self.isPreviewMode else { return }
            self.reloadOnQueue()
        }
    }

    /// Deletes one iPhone's samples from this Mac.
    func clearHistory(deviceId: String) {
        queue.async { [weak self] in
            guard let self, !self.isPreviewMode else { return }
            self.store.clear(deviceId: deviceId)
            self.reloadOnQueue()
        }
    }

    private func reloadOnQueue() {
        let now = Date()
        if !didPrune {
            didPrune = true
            store.pruneOldFiles(now: now)
        }
        let loaded = store.devices().map { device in
            PhoneResourceTimeline(device: device, samples: store.loadTodaySamples(deviceId: device.deviceId, now: now))
        }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.timelines != loaded else { return }
            self.timelines = loaded
        }
    }

    /// Test/preview helper: a monitor that shows `timelines` and never reads a file.
    @MainActor
    static func preview(
        timelines: [PhoneResourceTimeline], paired: [PhoneSyncDevice] = []
    ) -> PhoneResourceTelemetryMonitor {
        let monitor = PhoneResourceTelemetryMonitor()
        monitor.queue.sync { monitor.isPreviewMode = true }
        monitor.timelines = timelines
        monitor.setPairedPhones(paired)
        return monitor
    }
}
