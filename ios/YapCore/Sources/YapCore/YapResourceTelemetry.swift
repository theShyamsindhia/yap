import Foundation

// Yap's resource usage on the iPhone: how much memory and CPU it took, how warm the phone
// was and what the battery did, and what Yap was doing at the time. Numbers and one of a
// fixed set of activity names, never anything that was said, a transcript or a file name.
//
// Samples are kept as one small JSONL file a day in the app's own Application Support
// folder. When a Mac is paired they are sent to it (`POST /v1/telemetry`) and land in
// `~/Library/Application Support/yap/telemetry/iphone/<deviceId>/`, next to the Mac's own.

// MARK: - Activity Tag

/// What Yap was doing when a sample was taken.
public enum YapResourceActivityTag: String, Codable, CaseIterable, Sendable, Hashable {
    case idle
    case dictation
    case ambient
    case meeting
    /// A stopped meeting's speakers being told apart.
    case diarization
    /// Text being read out of a photo.
    case ocr
    case camera
    /// Talking to a paired Mac.
    case sync
    /// A summary being read aloud.
    case playback

    public var displayName: String {
        switch self {
        case .idle: return "Idle"
        case .dictation: return "Dictation"
        case .ambient: return "Ambient Listening"
        case .meeting: return "Meeting Recording"
        case .diarization: return "Identifying Speakers"
        case .ocr: return "Reading Text"
        case .camera: return "Camera"
        case .sync: return "Mac Sync"
        case .playback: return "Read Aloud"
        }
    }

    public var shortLabel: String {
        switch self {
        case .idle: return "Idle"
        case .dictation: return "Dictation"
        case .ambient: return "Ambient"
        case .meeting: return "Meeting"
        case .diarization: return "Speakers"
        case .ocr: return "OCR"
        case .camera: return "Camera"
        case .sync: return "Sync"
        case .playback: return "Read Aloud"
        }
    }

    /// The higher one names the sample when several are going on at once. A dictation
    /// outranks the meeting it pauses, and telling speakers apart outranks everything.
    public var priority: Int {
        switch self {
        case .idle: return 0
        case .sync: return 1
        case .playback: return 2
        case .ambient: return 3
        case .camera: return 4
        case .ocr: return 5
        case .meeting: return 6
        case .dictation: return 7
        case .diarization: return 8
        }
    }

    /// Work worth watching closely: sampled every 10 seconds instead of every 30, and
    /// still sampled while Yap is in the background.
    public var isActiveWorkload: Bool {
        switch self {
        case .dictation, .ambient, .meeting, .diarization, .ocr, .camera: return true
        case .idle, .sync, .playback: return false
        }
    }

    /// A recording or dictation: when one ends, what was measured is sent to the Mac.
    public var isRecording: Bool {
        switch self {
        case .dictation, .ambient, .meeting, .diarization: return true
        case .idle, .ocr, .camera, .sync, .playback: return false
        }
    }

    /// The one that names a sample when all of `tags` are going on. `idle` for none.
    public static func highestPriority<Tags: Sequence>(of tags: Tags) -> YapResourceActivityTag
    where Tags.Element == YapResourceActivityTag {
        tags.max { $0.priority < $1.priority } ?? .idle
    }
}

/// What Yap is doing right now, as the app knows it. Turned into the one tag a sample gets.
public struct YapResourceActivityState: Equatable, Sendable {
    public var isDictating: Bool
    public var isAmbientListening: Bool
    public var isRecordingMeeting: Bool
    public var isIdentifyingSpeakers: Bool
    public var isReadingText: Bool
    public var isCameraOpen: Bool
    public var isSyncing: Bool
    public var isReadingAloud: Bool

    public init(
        isDictating: Bool = false,
        isAmbientListening: Bool = false,
        isRecordingMeeting: Bool = false,
        isIdentifyingSpeakers: Bool = false,
        isReadingText: Bool = false,
        isCameraOpen: Bool = false,
        isSyncing: Bool = false,
        isReadingAloud: Bool = false
    ) {
        self.isDictating = isDictating
        self.isAmbientListening = isAmbientListening
        self.isRecordingMeeting = isRecordingMeeting
        self.isIdentifyingSpeakers = isIdentifyingSpeakers
        self.isReadingText = isReadingText
        self.isCameraOpen = isCameraOpen
        self.isSyncing = isSyncing
        self.isReadingAloud = isReadingAloud
    }

    public var tag: YapResourceActivityTag {
        var tags: [YapResourceActivityTag] = []
        if isDictating { tags.append(.dictation) }
        if isAmbientListening { tags.append(.ambient) }
        if isRecordingMeeting { tags.append(.meeting) }
        if isIdentifyingSpeakers { tags.append(.diarization) }
        if isReadingText { tags.append(.ocr) }
        if isCameraOpen { tags.append(.camera) }
        if isSyncing { tags.append(.sync) }
        if isReadingAloud { tags.append(.playback) }
        return YapResourceActivityTag.highestPriority(of: tags)
    }
}

// MARK: - Thermal & Battery

/// `ProcessInfo.ThermalState`, by its number.
public enum YapResourceThermalState: Int, Codable, Sendable, Comparable, CaseIterable {
    case nominal = 0
    case fair = 1
    case serious = 2
    case critical = 3

    public static func < (lhs: YapResourceThermalState, rhs: YapResourceThermalState) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    public var displayName: String {
        switch self {
        case .nominal: return "Nominal"
        case .fair: return "Fair"
        case .serious: return "Serious"
        case .critical: return "Critical"
        }
    }

    public init(_ state: ProcessInfo.ThermalState) {
        switch state {
        case .nominal: self = .nominal
        case .fair: self = .fair
        case .serious: self = .serious
        case .critical: self = .critical
        @unknown default: self = .nominal
        }
    }
}

public enum YapResourceBatteryState: String, Codable, Sendable, CaseIterable {
    case unknown
    case unplugged
    case charging
    case full
}

// MARK: - Sample

/// One measurement of Yap on this iPhone.
///
/// On disk and on the wire a sample is one short JSON object. `t`, `m`, `c` and `a` mean
/// what they mean in the Mac's own resource files; the rest only an iPhone has, and each
/// is left out when it is not known.
public struct YapResourceSample: Codable, Equatable, Sendable, Identifiable {
    public var timestamp: Date
    /// The physical memory footprint in MB: `task_vm_info.phys_footprint`, the number iOS
    /// holds against Yap's memory limit.
    public var memoryMB: Double
    /// CPU across all of Yap's threads. 100 is one core kept busy.
    public var cpuPercent: Double
    public var activity: YapResourceActivityTag
    public var thermalState: YapResourceThermalState?
    /// 0 to 100.
    public var batteryLevel: Int?
    public var batteryState: YapResourceBatteryState?
    public var lowPowerMode: Bool?
    public var isBackgrounded: Bool?

    public var id: TimeInterval { timestamp.timeIntervalSince1970 }

    /// The sample's time in tenths of a second, which is as finely as it is written down.
    /// Two samples are the same sample when this is the same.
    public var tenths: Int64 { Self.tenths(timestamp) }

    public static func tenths(_ date: Date) -> Int64 {
        let scaled = (date.timeIntervalSince1970 * 10).rounded()
        guard scaled.isFinite, abs(scaled) < 9e17 else { return 0 }
        return Int64(scaled)
    }

    /// Whether Yap was working: something other than idle, or the CPU busy all the same.
    public var isActiveCompute: Bool {
        activity != .idle || cpuPercent >= YapResourceUsageSummary.activeCPUThresholdPercent
    }

    private enum CodingKeys: String, CodingKey {
        case t, m, c, a, th, bl, bs, lp, bg
    }

    public init(
        timestamp: Date,
        memoryMB: Double,
        cpuPercent: Double,
        activity: YapResourceActivityTag,
        thermalState: YapResourceThermalState? = nil,
        batteryLevel: Int? = nil,
        batteryState: YapResourceBatteryState? = nil,
        lowPowerMode: Bool? = nil,
        isBackgrounded: Bool? = nil
    ) {
        self.timestamp = timestamp
        self.memoryMB = max(0, memoryMB.isFinite ? memoryMB : 0)
        self.cpuPercent = max(0, cpuPercent.isFinite ? cpuPercent : 0)
        self.activity = activity
        self.thermalState = thermalState
        self.batteryLevel = batteryLevel.map { min(100, max(0, $0)) }
        self.batteryState = batteryState
        self.lowPowerMode = lowPowerMode
        self.isBackgrounded = isBackgrounded
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let epoch = try c.decode(Double.self, forKey: .t)
        let memory = try c.decode(Double.self, forKey: .m)
        let cpu = try c.decode(Double.self, forKey: .c)
        guard epoch.isFinite, epoch > 0 else {
            throw DecodingError.dataCorruptedError(forKey: .t, in: c, debugDescription: "Not a time")
        }
        // An activity or a state a later build writes is not a reason to lose the numbers.
        let activity = (try? c.decodeIfPresent(String.self, forKey: .a))
            .flatMap { $0 }.flatMap(YapResourceActivityTag.init(rawValue:)) ?? .idle
        let thermal = (try? c.decodeIfPresent(Int.self, forKey: .th))
            .flatMap { $0 }.flatMap(YapResourceThermalState.init(rawValue:))
        let level = (try? c.decodeIfPresent(Int.self, forKey: .bl)).flatMap { $0 }
        let battery = (try? c.decodeIfPresent(String.self, forKey: .bs))
            .flatMap { $0 }.flatMap(YapResourceBatteryState.init(rawValue:))
        self.init(
            timestamp: Date(timeIntervalSince1970: epoch),
            memoryMB: memory,
            cpuPercent: cpu,
            activity: activity,
            thermalState: thermal,
            batteryLevel: level.flatMap { (0...100).contains($0) ? $0 : nil },
            batteryState: battery,
            lowPowerMode: (try? c.decodeIfPresent(Bool.self, forKey: .lp)).flatMap { $0 },
            isBackgrounded: (try? c.decodeIfPresent(Bool.self, forKey: .bg)).flatMap { $0 }
        )
    }

    public func encode(to encoder: Encoder) throws {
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

// MARK: - Summary

/// What a day's samples add up to.
public struct YapResourceUsageSummary: Equatable, Sendable {
    /// An idle sample with the CPU at or over this still counts as Yap working.
    public static let activeCPUThresholdPercent: Double = 12.0
    /// The most time between two samples that is counted as watched. Yap suspended in the
    /// background takes no samples, and that time was not spent working.
    public static let maxAttributedGapSeconds: TimeInterval = 60.0
    /// Two battery readings further apart than this say nothing about what Yap used: the
    /// phone was asleep, or Yap was not running.
    public static let maxBatteryGapSeconds: TimeInterval = 120.0
    /// Less time on battery than this is too little to work a rate out from.
    public static let minBatteryObservedSeconds: TimeInterval = 300.0

    public let sampleCount: Int
    public let currentMemoryMB: Double
    public let currentCPUPercent: Double
    public let currentActivity: YapResourceActivityTag
    public let peakMemoryMB: Double
    public let peakMemoryTimestamp: Date?
    public let peakMemoryActivity: YapResourceActivityTag?
    public let peakCPUPercent: Double
    public let idleAverageMemoryMB: Double?
    public let activeComputeSeconds: TimeInterval
    public let monitoredSeconds: TimeInterval
    public let activeComputePercent: Double
    /// The warmest the phone was. `nil` when no sample says.
    public let peakThermalState: YapResourceThermalState?
    /// The thermal state of the latest sample that has one.
    public let currentThermalState: YapResourceThermalState?
    /// Percent of battery an hour while on battery and being sampled. `nil` until at least
    /// five minutes of that have been seen. This is the whole phone's, not Yap's alone.
    public let batteryDrainPerHour: Double?
    /// The time on battery that rate was worked out over.
    public let batteryObservedSeconds: TimeInterval
    public let currentBatteryLevel: Int?
    public let currentBatteryState: YapResourceBatteryState?
    public let latestTimestamp: Date?

    public static let empty = YapResourceUsageSummary(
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
        activeComputePercent: 0,
        peakThermalState: nil,
        currentThermalState: nil,
        batteryDrainPerHour: nil,
        batteryObservedSeconds: 0,
        currentBatteryLevel: nil,
        currentBatteryState: nil,
        latestTimestamp: nil
    )

    public static func compute(from samples: [YapResourceSample]) -> YapResourceUsageSummary {
        guard !samples.isEmpty else { return .empty }
        let ordered = samples.sorted { $0.timestamp < $1.timestamp }
        let latest = ordered[ordered.count - 1]

        var peakMemory = ordered[0]
        var peakCPU = ordered[0].cpuPercent
        var idleMemorySum = 0.0
        var idleCount = 0
        var activeSampleCount = 0
        var peakThermal: YapResourceThermalState?
        var currentThermal: YapResourceThermalState?
        var currentLevel: Int?
        var currentBattery: YapResourceBatteryState?

        for sample in ordered {
            if sample.memoryMB > peakMemory.memoryMB { peakMemory = sample }
            peakCPU = max(peakCPU, sample.cpuPercent)
            if sample.activity == .idle, sample.cpuPercent < activeCPUThresholdPercent {
                idleMemorySum += sample.memoryMB
                idleCount += 1
            }
            if sample.isActiveCompute { activeSampleCount += 1 }
            if let thermal = sample.thermalState {
                peakThermal = max(peakThermal ?? thermal, thermal)
                currentThermal = thermal
            }
            if let level = sample.batteryLevel { currentLevel = level }
            if let battery = sample.batteryState { currentBattery = battery }
        }

        var activeSeconds: TimeInterval = 0
        var monitoredSeconds: TimeInterval = 0
        var drained = 0.0
        var onBatterySeconds: TimeInterval = 0
        for index in ordered.indices.dropFirst() {
            let previous = ordered[index - 1]
            let sample = ordered[index]
            let delta = sample.timestamp.timeIntervalSince(previous.timestamp)
            guard delta > 0 else { continue }
            let attributed = min(delta, maxAttributedGapSeconds)
            monitoredSeconds += attributed
            if sample.isActiveCompute { activeSeconds += attributed }

            // Battery: only between two readings taken on battery, close enough together
            // that Yap was running for all of the time between them. Time on the charger
            // and time asleep count neither as drain nor as time.
            guard delta <= maxBatteryGapSeconds,
                  previous.batteryState == .unplugged, sample.batteryState == .unplugged,
                  let before = previous.batteryLevel, let after = sample.batteryLevel
            else { continue }
            onBatterySeconds += delta
            drained += Double(before - after)
        }

        let activePercent: Double
        if monitoredSeconds > 0 {
            activePercent = min(100, max(0, activeSeconds / monitoredSeconds * 100))
        } else {
            activePercent = min(100, max(0, Double(activeSampleCount) / Double(ordered.count) * 100))
        }
        var drainPerHour: Double?
        if onBatterySeconds >= minBatteryObservedSeconds {
            drainPerHour = max(0, drained) / (onBatterySeconds / 3600)
        }

        return YapResourceUsageSummary(
            sampleCount: ordered.count,
            currentMemoryMB: latest.memoryMB,
            currentCPUPercent: latest.cpuPercent,
            currentActivity: latest.activity,
            peakMemoryMB: peakMemory.memoryMB,
            peakMemoryTimestamp: peakMemory.timestamp,
            peakMemoryActivity: peakMemory.activity,
            peakCPUPercent: peakCPU,
            idleAverageMemoryMB: idleCount > 0 ? idleMemorySum / Double(idleCount) : nil,
            activeComputeSeconds: activeSeconds,
            monitoredSeconds: monitoredSeconds,
            activeComputePercent: activePercent,
            peakThermalState: peakThermal,
            currentThermalState: currentThermal,
            batteryDrainPerHour: drainPerHour,
            batteryObservedSeconds: onBatterySeconds,
            currentBatteryLevel: currentLevel,
            currentBatteryState: currentBattery,
            latestTimestamp: latest.timestamp
        )
    }
}

// MARK: - Wire Format (`POST /v1/telemetry`)

/// Body of `POST /v1/telemetry`: samples a paired Mac has not been sent yet, oldest first.
public struct YapResourceTelemetryUploadRequest: Codable, Equatable, Sendable {
    public static let path = "/v1/telemetry"

    public var deviceId: String
    public var deviceName: String
    public var appVersion: String
    public var osVersion: String
    public var samples: [YapResourceSample]

    public init(
        deviceId: String,
        deviceName: String,
        appVersion: String,
        osVersion: String,
        samples: [YapResourceSample]
    ) {
        self.deviceId = deviceId
        self.deviceName = deviceName
        self.appVersion = appVersion
        self.osVersion = osVersion
        self.samples = samples
    }
}

/// `200 OK` body of `POST /v1/telemetry`: how many of the samples the Mac took.
public struct YapResourceTelemetryUploadResponse: Codable, Equatable, Sendable {
    public var ok: Bool
    public var accepted: Int

    public init(ok: Bool, accepted: Int) {
        self.ok = ok
        self.accepted = accepted
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ok = try c.decodeIfPresent(Bool.self, forKey: .ok) ?? false
        accepted = try c.decodeIfPresent(Int.self, forKey: .accepted) ?? 0
    }
}

// MARK: - Store

/// How far one paired Mac has been sent the samples, and when it last took some.
public struct YapResourceSyncWatermark: Codable, Equatable, Sendable {
    /// The time of the newest sample the Mac has answered `200` for, seconds since 1970.
    public var lastSyncedTimestamp: Double
    /// Local clock when that answer came.
    public var syncedAt: Double

    public init(lastSyncedTimestamp: Double, syncedAt: Double) {
        self.lastSyncedTimestamp = lastSyncedTimestamp
        self.syncedAt = syncedAt
    }
}

/// The resource samples kept on this iPhone: one append-only JSONL file a day, a week of
/// them, and a note of how far each paired Mac has been sent them.
///
/// A sample is on disk the moment it is taken, and a Mac's watermark only moves once that
/// Mac has answered `200`. So nothing is lost when Yap is killed between the two: the same
/// samples go out again, and the Mac keeps one copy of each. And a watermark never moves
/// back, so nothing is sent for ever.
public final class YapResourceTelemetryStore: @unchecked Sendable {
    public static let defaultRetentionDays = 7
    /// The most samples one upload carries.
    public static let maxBatchSamples = 400
    static let filePrefix = "resources-"
    static let fileExtension = "jsonl"
    static let watermarkFileName = "sync-watermarks.json"

    /// `Application Support/telemetry` in the app's own container. Only Yap itself samples,
    /// so this is not in the App Group the keyboard and the Live Activity share.
    public static var defaultDirectory: URL {
        let base = (try? FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true
        )) ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("telemetry", isDirectory: true)
    }

    public static let shared = YapResourceTelemetryStore()

    public let directory: URL
    public let calendar: Calendar

    private let lock = NSLock()
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()
    /// Read from disk once, then kept: `nil` until then.
    private var watermarks: [String: YapResourceSyncWatermark]?
    /// The newest sample written by this process, so the same tenth of a second is not
    /// written twice.
    private var lastAppendedTenths: Int64?
    private var didPrepareDirectory = false

    public init(directory: URL = YapResourceTelemetryStore.defaultDirectory, calendar: Calendar = .current) {
        self.directory = directory
        self.calendar = calendar
    }

    // MARK: Days

    /// `yyyy-MM-dd` for `date`, in the calendar's time zone.
    public func dayKey(for date: Date) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 1970, parts.month ?? 1, parts.day ?? 1)
    }

    /// The start of the day a `yyyy-MM-dd` names, or `nil` when it names none.
    public func date(fromDayKey key: String) -> Date? {
        let parts = key.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0].count == 4, parts[1].count == 2, parts[2].count == 2,
              let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2])
        else { return nil }
        var components = DateComponents()
        components.calendar = calendar
        components.timeZone = calendar.timeZone
        components.year = year
        components.month = month
        components.day = day
        guard let date = calendar.date(from: components) else { return nil }
        // 2026-02-31 would come back as a day in March.
        return dayKey(for: date) == key ? date : nil
    }

    public func fileURL(for date: Date) -> URL {
        directory.appendingPathComponent("\(Self.filePrefix)\(dayKey(for: date)).\(Self.fileExtension)")
    }

    private func day(ofFile url: URL) -> Date? {
        guard url.pathExtension == Self.fileExtension else { return nil }
        let stem = url.deletingPathExtension().lastPathComponent
        guard stem.hasPrefix(Self.filePrefix) else { return nil }
        return date(fromDayKey: String(stem.dropFirst(Self.filePrefix.count)))
    }

    // MARK: Writing

    /// Adds one sample to its day's file. Returns whether it was written.
    @discardableResult
    public func append(_ sample: YapResourceSample) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let tenths = sample.tenths
        guard tenths != lastAppendedTenths, var line = try? encoder.encode(sample) else { return false }
        line.append(0x0A)
        prepareDirectory()
        let url = fileURL(for: sample.timestamp)
        let descriptor = open(url.path, O_WRONLY | O_APPEND | O_CREAT | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { return false }
        defer { close(descriptor) }
        // One `write` for the whole line: it is either all there or, if Yap is killed
        // right now, a line that does not parse and is skipped when the file is read.
        let written = line.withUnsafeBytes { write(descriptor, $0.baseAddress, $0.count) }
        guard written == line.count else { return false }
        lastAppendedTenths = tenths
        return true
    }

    private func prepareDirectory() {
        guard !didPrepareDirectory else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        // Measurements of this iPhone are of no use on the next one.
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var folder = directory
        try? folder.setResourceValues(values)
        didPrepareDirectory = true
    }

    // MARK: Reading

    /// The samples of the day `now` is in, up to `now`, oldest first.
    public func loadTodaySamples(now: Date = Date()) -> [YapResourceSample] {
        lock.lock()
        defer { lock.unlock() }
        let start = calendar.startOfDay(for: now)
        return readSamples(at: fileURL(for: now)).filter { $0.timestamp >= start && $0.timestamp <= now }
    }

    /// Every sample still kept, oldest first.
    public func loadAllSamples() -> [YapResourceSample] {
        lock.lock()
        defer { lock.unlock() }
        return dayFiles().flatMap { readSamples(at: $0.url) }.sorted { $0.timestamp < $1.timestamp }
    }

    /// A file's samples, oldest first. A line that is not a sample is skipped: the last
    /// line of a file Yap was killed while writing, or anything else that got in there.
    private func readSamples(at url: URL) -> [YapResourceSample] {
        guard let data = try? Data(contentsOf: url), !data.isEmpty else { return [] }
        var samples: [YapResourceSample] = []
        for line in data.split(separator: 0x0A, omittingEmptySubsequences: true) {
            guard let sample = try? decoder.decode(YapResourceSample.self, from: Data(line)) else { continue }
            samples.append(sample)
        }
        return samples.sorted { $0.timestamp < $1.timestamp }
    }

    /// The day files there are, oldest day first.
    private func dayFiles() -> [(url: URL, day: Date)] {
        let items = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return items.compactMap { url in day(ofFile: url).map { (url, $0) } }.sorted { $0.day < $1.day }
    }

    // MARK: Retention

    /// Deletes the files of days more than `retentionDays` before today. Returns how many.
    @discardableResult
    public func pruneOldFiles(
        retentionDays: Int = YapResourceTelemetryStore.defaultRetentionDays,
        now: Date = Date()
    ) -> Int {
        lock.lock()
        defer { lock.unlock() }
        let today = calendar.startOfDay(for: now)
        guard let cutoff = calendar.date(byAdding: .day, value: -max(1, retentionDays), to: today) else { return 0 }
        var removed = 0
        for file in dayFiles() where file.day < cutoff {
            if (try? FileManager.default.removeItem(at: file.url)) != nil { removed += 1 }
        }
        return removed
    }

    /// Deletes every sample. The watermarks stay, so nothing older than them is ever sent.
    public func clearSamples() {
        lock.lock()
        defer { lock.unlock() }
        for file in dayFiles() {
            try? FileManager.default.removeItem(at: file.url)
        }
        lastAppendedTenths = nil
    }

    // MARK: Sending To A Mac

    /// The oldest samples `macID` has not been sent, at most `limit` of them. Does not move
    /// the watermark: call `markSynced` once the Mac has answered `200`.
    public func pendingSamples(
        forMacID macID: UUID,
        limit: Int = YapResourceTelemetryStore.maxBatchSamples
    ) -> [YapResourceSample] {
        lock.lock()
        defer { lock.unlock() }
        guard limit > 0 else { return [] }
        let watermark = loadWatermarks()[macID.uuidString]?.lastSyncedTimestamp
        let after = watermark.map { YapResourceSample.tenths(Date(timeIntervalSince1970: $0)) }
        // A file from well before the watermark's day holds nothing new and is not opened.
        // The day just before it still is: a day is named in the time zone the iPhone was
        // in when the sample was taken, and a flight can make two days' files overlap.
        let firstDay = watermark
            .map { calendar.startOfDay(for: Date(timeIntervalSince1970: $0)) }
            .flatMap { calendar.date(byAdding: .day, value: -1, to: $0) }
        var pending: [YapResourceSample] = []
        var isFull = false
        for file in dayFiles() {
            if let firstDay, file.day < firstDay { continue }
            for sample in readSamples(at: file.url) {
                if let after, sample.tenths <= after { continue }
                pending.append(sample)
            }
            // Enough already, and for the same reason one more file was read after that:
            // these are the oldest `limit` there are.
            if isFull { break }
            isFull = pending.count >= limit
        }
        pending.sort { $0.timestamp < $1.timestamp }
        return Array(pending.prefix(limit))
    }

    /// Records that `macID` has every sample up to and including `timestamp`. A time before
    /// what it already has changes nothing.
    public func markSynced(upTo timestamp: Date, forMacID macID: UUID, at now: Date = Date()) {
        lock.lock()
        defer { lock.unlock() }
        var all = loadWatermarks()
        let value = Double(YapResourceSample.tenths(timestamp)) / 10
        if let existing = all[macID.uuidString], existing.lastSyncedTimestamp >= value {
            // Nothing new went, but the Mac did answer.
            all[macID.uuidString]?.syncedAt = max(existing.syncedAt, now.timeIntervalSince1970)
        } else {
            all[macID.uuidString] = YapResourceSyncWatermark(
                lastSyncedTimestamp: value, syncedAt: now.timeIntervalSince1970)
        }
        saveWatermarks(all)
    }

    /// The time of the newest sample `macID` has. `nil` when it has none.
    public func lastSyncedTimestamp(forMacID macID: UUID) -> Date? {
        lock.lock()
        defer { lock.unlock() }
        return loadWatermarks()[macID.uuidString].map { Date(timeIntervalSince1970: $0.lastSyncedTimestamp) }
    }

    /// When `macID` last took samples. `nil` when it never has.
    public func lastSyncedAt(forMacID macID: UUID) -> Date? {
        lock.lock()
        defer { lock.unlock() }
        return loadWatermarks()[macID.uuidString].map { Date(timeIntervalSince1970: $0.syncedAt) }
    }

    /// Forgets how far Macs that are no longer paired were sent the samples.
    public func retainWatermarks(forMacIDs macIDs: Set<UUID>) {
        lock.lock()
        defer { lock.unlock() }
        let keep = Set(macIDs.map(\.uuidString))
        let all = loadWatermarks()
        let kept = all.filter { keep.contains($0.key) }
        guard kept.count != all.count else { return }
        saveWatermarks(kept)
    }

    private var watermarkURL: URL {
        directory.appendingPathComponent(Self.watermarkFileName)
    }

    private func loadWatermarks() -> [String: YapResourceSyncWatermark] {
        if let watermarks { return watermarks }
        var loaded: [String: YapResourceSyncWatermark] = [:]
        if let data = try? Data(contentsOf: watermarkURL),
           let decoded = try? decoder.decode([String: YapResourceSyncWatermark].self, from: data) {
            loaded = decoded
        }
        watermarks = loaded
        return loaded
    }

    private func saveWatermarks(_ all: [String: YapResourceSyncWatermark]) {
        watermarks = all
        prepareDirectory()
        let writer = JSONEncoder()
        writer.outputFormatting = [.sortedKeys]
        guard let data = try? writer.encode(all) else { return }
        // Written beside the file and moved over it: never half a file.
        try? data.write(to: watermarkURL, options: .atomic)
    }
}

// MARK: - Uploading

/// Who the samples are from, as the Mac files them.
public struct YapResourceTelemetryIdentity: Equatable, Sendable {
    public var deviceId: String
    public var deviceName: String
    public var appVersion: String
    public var osVersion: String

    public init(deviceId: String, deviceName: String, appVersion: String, osVersion: String) {
        self.deviceId = deviceId
        self.deviceName = deviceName
        self.appVersion = appVersion
        self.osVersion = osVersion
    }
}

/// What one go at sending a Mac its samples came to.
public struct YapResourceTelemetryFlushResult: Equatable, Sendable {
    /// Samples the Mac answered `200` for.
    public var sentSamples: Int
    public var batches: Int
    /// The address that answered. `nil` when none did, or there was nothing to send.
    public var reached: YapSyncEndpoint?
    /// Why it stopped short. `nil` when everything that was tried went.
    public var failure: YapPeerSyncError?
    /// More is waiting than this go was allowed to send.
    public var hasMore: Bool

    public var succeeded: Bool { failure == nil }

    public init(
        sentSamples: Int = 0,
        batches: Int = 0,
        reached: YapSyncEndpoint? = nil,
        failure: YapPeerSyncError? = nil,
        hasMore: Bool = false
    ) {
        self.sentSamples = sentSamples
        self.batches = batches
        self.reached = reached
        self.failure = failure
        self.hasMore = hasMore
    }
}

/// Sends one paired Mac the samples it has not had, a batch at a time.
///
/// It goes the way `POST /v1/logs` goes: the Mac's own bearer token, and its addresses
/// tried in turn until one answers, where only a connection failure moves on to the next.
/// A batch counts as sent on a `200` and nothing else. Anything other than that ends the
/// go, and the same samples are waiting for the next one.
public struct YapResourceTelemetryUploader: Sendable {
    /// A backlog is sent in at most this many requests at a time.
    public static let defaultMaxBatches = 6

    public let store: YapResourceTelemetryStore
    public let client: YapPeerSyncClient

    public init(store: YapResourceTelemetryStore, client: YapPeerSyncClient) {
        self.store = store
        self.client = client
    }

    public func flush(
        macID: UUID,
        token: String,
        candidates: [YapSyncEndpoint],
        identity: YapResourceTelemetryIdentity,
        maxBatches: Int = YapResourceTelemetryUploader.defaultMaxBatches,
        batchLimit: Int = YapResourceTelemetryStore.maxBatchSamples,
        timeout: TimeInterval? = nil
    ) async -> YapResourceTelemetryFlushResult {
        var result = YapResourceTelemetryFlushResult()
        guard !candidates.isEmpty else {
            result.failure = .invalidEndpoint
            return result
        }
        for _ in 0..<max(1, maxBatches) {
            let batch = store.pendingSamples(forMacID: macID, limit: batchLimit)
            guard let newest = batch.last else {
                result.hasMore = false
                return result
            }
            let upload = YapResourceTelemetryUploadRequest(
                deviceId: identity.deviceId,
                deviceName: identity.deviceName,
                appVersion: identity.appVersion,
                osVersion: identity.osVersion,
                samples: batch
            )
            do {
                if let reached = result.reached {
                    try await client.uploadTelemetry(reached, token: token, upload: upload, timeout: timeout)
                } else {
                    result.reached = try await sendToFirstReachable(
                        candidates, token: token, upload: upload, timeout: timeout)
                }
            } catch let error as YapPeerSyncError {
                result.failure = error
                result.hasMore = true
                return result
            } catch {
                result.failure = .badResponse
                result.hasMore = true
                return result
            }
            // The Mac has them. Samples it found fault with and dropped are not sent
            // again either: they would be dropped again, for ever.
            store.markSynced(upTo: newest.timestamp, forMacID: macID)
            result.sentSamples += batch.count
            result.batches += 1
            result.hasMore = batch.count >= batchLimit
            if !result.hasMore { return result }
        }
        return result
    }

    private func sendToFirstReachable(
        _ candidates: [YapSyncEndpoint],
        token: String,
        upload: YapResourceTelemetryUploadRequest,
        timeout: TimeInterval?
    ) async throws -> YapSyncEndpoint {
        var lastError = YapPeerSyncError.unreachable("")
        for candidate in candidates {
            do {
                try await client.uploadTelemetry(candidate, token: token, upload: upload, timeout: timeout)
                return candidate
            } catch let error as YapPeerSyncError {
                switch error {
                case .unreachable, .timedOut, .invalidEndpoint:
                    lastError = error
                default:
                    throw error
                }
            }
        }
        throw lastError
    }
}
