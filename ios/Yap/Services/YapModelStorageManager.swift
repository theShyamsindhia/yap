import FluidAudio
import Foundation
import YapCore

/// Model Storage & Tiers: measures this iPhone, recommends a tier, and installs or trims
/// the cached model packs behind it.
///
/// Only FluidAudio's own cache folders are ever written to or deleted. Dictations,
/// vocabulary, snippets, Ambient turns and marked moments live in Yap's shared container
/// and are never touched from here.
@MainActor
final class YapModelStorageManager: ObservableObject {
    struct Reading: Equatable, Sendable {
        var freeBytes: Int64 = 0
        var totalBytes: Int64 = 0
        var physicalMemoryBytes: UInt64 = ProcessInfo.processInfo.physicalMemory
        /// Bytes on disk per pack, including a partly finished download.
        var componentBytes: [YapModelComponent: Int64] = [:]
        /// Packs that are complete and ready to load.
        var installed: Set<YapModelComponent> = []
        /// Everything in the model cache, attributed to a pack or not.
        var modelBytes: Int64 = 0
        var hasMeasured = false
    }

    enum Activity: Equatable {
        case idle
        case installing(tier: YapModelTier, progress: Double, message: String)
        case trimming
    }

    @Published private(set) var reading = Reading()
    @Published private(set) var activity: Activity = .idle
    /// A short explanation when an install could not start or did not finish.
    @Published var notice: String?

    private let speech: YapSpeechService
    private let tasks: YapBackgroundTaskManager
    private var cancelRequested = false

    init(speech: YapSpeechService, tasks: YapBackgroundTaskManager) {
        self.speech = speech
        self.tasks = tasks
    }

    // MARK: - Derived State

    var recommendation: YapModelRecommendation {
        YapModelRecommendation(
            physicalMemoryBytes: reading.physicalMemoryBytes,
            freeBytes: reading.freeBytes
        )
    }

    func plan(for tier: YapModelTier) -> YapModelTierPlan {
        YapModelTierPlan(
            tier: tier,
            installedBytes: reading.componentBytes,
            installed: reading.installed,
            freeBytes: reading.freeBytes
        )
    }

    /// The tier being downloaded right now, if any.
    var installingTier: YapModelTier? {
        if case .installing(let tier, _, _) = activity { return tier }
        return nil
    }

    /// The storage bar. What is still to come is only shown for a download that is running:
    /// choosing a tier no longer reserves anything.
    var bar: YapStorageBar {
        YapStorageBar(
            modelBytes: reading.modelBytes,
            pendingBytes: installingTier.map { plan(for: $0).downloadBytes } ?? 0,
            freeBytes: reading.freeBytes,
            totalBytes: reading.totalBytes
        )
    }

    /// Bytes on disk for the packs of `tier`.
    func installedBytes(for tier: YapModelTier) -> Int64 {
        tier.components.reduce(Int64(0)) { $0 + (reading.componentBytes[$1] ?? 0) }
    }

    /// What can be removed right now.
    var removals: [YapModelRemoval] {
        YapModelRemoval.available(installedBytes: reading.componentBytes)
    }

    /// The highest tier whose packs are all on disk.
    var installedTier: YapModelTier {
        YapModelTier.allCases.last(where: { plan(for: $0).isInstalled }) ?? .core
    }

    var isBusy: Bool {
        activity != .idle
    }

    // MARK: - Measuring

    func refresh() async {
        let measured = await Task.detached(priority: .utility) {
            Self.measure()
        }.value
        reading = measured
    }

    private nonisolated static func measure() -> Reading {
        var reading = Reading()
        let home = URL(fileURLWithPath: NSHomeDirectory())
        if let values = try? home.resourceValues(forKeys: [
            .volumeAvailableCapacityForImportantUsageKey,
            .volumeTotalCapacityKey
        ]) {
            reading.freeBytes = values.volumeAvailableCapacityForImportantUsage ?? 0
            reading.totalBytes = Int64(values.volumeTotalCapacity ?? 0)
        }

        for component in YapModelComponent.allCases {
            let directory = directory(for: component)
            let bytes = directorySize(directory)
            if bytes > 0 {
                reading.componentBytes[component] = bytes
            }
            if isInstalled(component, at: directory) {
                reading.installed.insert(component)
            }
        }
        reading.modelBytes = max(
            cacheRoots().reduce(0) { $0 + directorySize($1) },
            reading.componentBytes.values.reduce(0, +)
        )
        reading.hasMeasured = true
        return reading
    }

    /// Where FluidAudio keeps each pack.
    nonisolated static func directory(for component: YapModelComponent) -> URL {
        switch component {
        case .parakeet:
            return AsrModels.defaultCacheDirectory(for: .v3)
        case .speakers:
            return DiarizerModels.defaultModelsDirectory()
        case .voiceActivity:
            return MLModelConfigurationUtils.defaultModelsDirectory(for: .vad)
        }
    }

    /// FluidAudio's cache folders under Application Support. On a case-insensitive volume
    /// (the Simulator) the two names are one folder, so it is only listed once.
    nonisolated static func cacheRoots() -> [URL] {
        guard let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            return []
        }
        let primary = support.appendingPathComponent("FluidAudio", isDirectory: true)
        let secondary = support.appendingPathComponent("fluidaudio", isDirectory: true)
        func identity(_ url: URL) -> NSObject? {
            (try? url.resourceValues(forKeys: [.fileResourceIdentifierKey]))?.fileResourceIdentifier as? NSObject
        }
        if let a = identity(primary), let b = identity(secondary), a.isEqual(b) {
            return [primary]
        }
        return [primary, secondary]
    }

    private nonisolated static let markerName = ".yap-installed"

    private nonisolated static func isInstalled(_ component: YapModelComponent, at directory: URL) -> Bool {
        switch component {
        case .parakeet:
            return AsrModels.modelsExist(at: directory, version: .v3)
        case .speakers, .voiceActivity:
            // Written by Yap after the pack downloaded and loaded once.
            return FileManager.default.fileExists(atPath: directory.appendingPathComponent(markerName).path)
        }
    }

    private nonisolated static func directorySize(_ directory: URL) -> Int64 {
        let keys: [URLResourceKey] = [.isRegularFileKey, .totalFileAllocatedSizeKey, .fileAllocatedSizeKey]
        guard let enumerator = FileManager.default.enumerator(
            at: directory,
            includingPropertiesForKeys: keys,
            options: [],
            errorHandler: nil
        ) else { return 0 }
        var total: Int64 = 0
        for case let url as URL in enumerator {
            guard let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true else {
                continue
            }
            total += Int64(values.totalFileAllocatedSize ?? values.fileAllocatedSize ?? 0)
        }
        return total
    }

    // MARK: - Install / Upgrade

    /// Downloads whatever `tier` is still missing. Runs as a continued background task on
    /// iOS 26 and later, so it carries on if the user leaves Yap.
    func install(_ tier: YapModelTier) async {
        guard activity == .idle else { return }
        await refresh()
        let plan = plan(for: tier)
        guard !plan.isInstalled else { return }
        guard plan.hasEnoughSpace else {
            let needed = plan.downloadBytes + YapModelTier.installHeadroomBytes
            notice = "\(tier.displayName) needs about \(YapByteSize.format(needed)) free. This iPhone has \(YapByteSize.format(reading.freeBytes))."
            return
        }

        notice = nil
        cancelRequested = false
        activity = .installing(tier: tier, progress: 0.01, message: "Starting")
        let missing = plan.missing

        // Keep the storage bar moving with the download instead of jumping at the end.
        let meter = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled else { return }
                await self?.refresh()
            }
        }
        defer { meter.cancel() }

        let finished = await tasks.run(
            .modelDownload,
            title: "Downloading Yap Speech Model",
            subtitle: "Parakeet Core ML · On-Device"
        ) { [weak self] progress in
            guard let self else { return false }
            return await self.download(missing, tier: tier, progress: progress)
        }

        activity = .idle
        await refresh()
        if !finished, !cancelRequested {
            notice = "The download didn't finish. Check your connection and try again."
        }
    }

    func cancelInstall() {
        guard case .installing = activity else { return }
        cancelRequested = true
        tasks.cancel(.modelDownload)
    }

    private func download(
        _ components: [YapModelComponent],
        tier: YapModelTier,
        progress: YapBackgroundProgress
    ) async -> Bool {
        let total = Double(max(1, components.reduce(0) { $0 + $1.approxBytes }))
        var completed = 0.0

        for component in components {
            if Task.isCancelled { return false }
            let weight = Double(component.approxBytes)
            let base = completed
            let report: @MainActor (Double, String) -> Void = { [weak self] fraction, message in
                guard let self, case .installing = self.activity else { return }
                let overall = min(0.995, (base + weight * min(1, max(0, fraction))) / total)
                self.activity = .installing(tier: tier, progress: overall, message: message)
                progress.report(overall, message: message)
            }

            let succeeded: Bool
            switch component {
            case .parakeet:
                succeeded = await speech.warmUpParakeet(onProgress: report)
            case .speakers, .voiceActivity:
                report(0, "Downloading \(component.displayName)")
                succeeded = await Self.fetch(component) { fraction in
                    Task { @MainActor in
                        report(fraction, "Downloading \(component.displayName)")
                    }
                }
            }
            guard succeeded, !Task.isCancelled else { return false }
            completed += weight
        }

        progress.report(1, message: "Ready")
        return true
    }

    /// Downloads and compiles one of the extra packs, then marks it complete. The loaded
    /// models are let go again straight away; only the files on disk are kept.
    private nonisolated static func fetch(
        _ component: YapModelComponent,
        progress: @escaping @Sendable (Double) -> Void
    ) async -> Bool {
        let handler: ProgressHandler = { update in
            progress(update.fractionCompleted)
        }
        do {
            switch component {
            case .speakers:
                _ = try await DiarizerModels.download(progressHandler: handler)
            case .voiceActivity:
                _ = try await VadManager(progressHandler: handler)
            case .parakeet:
                return false
            }
            try Task.checkCancellation()
            let directory = directory(for: component)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try Data().write(to: directory.appendingPathComponent(markerName))
            return true
        } catch {
            return false
        }
    }

    // MARK: - Removing Downloads

    /// Deletes the cached weights of one group of packs. Nothing else is removed.
    func remove(_ removal: YapModelRemoval) async {
        guard activity == .idle else { return }
        activity = .trimming
        notice = nil

        let doomed = removal.components
        if doomed.contains(.parakeet) {
            // Core ML keeps the files open while the model is loaded.
            await speech.releaseParakeet()
        }
        // With nothing of Yap's left afterwards, clear the model cache folders outright, so
        // the remains of an unfinished download go too.
        let remaining = Set(reading.componentBytes.filter { $0.value > 0 }.keys).subtracting(doomed)
        let removeEverything = remaining.isEmpty
        await Task.detached(priority: .utility) {
            for component in doomed {
                try? FileManager.default.removeItem(at: Self.directory(for: component))
            }
            if removeEverything {
                for root in Self.cacheRoots() where Self.isModelCacheRoot(root) {
                    try? FileManager.default.removeItem(at: root)
                }
            }
        }.value

        await speech.refreshParakeetStatus()
        activity = .idle
        await refresh()
    }

    /// Guards the one place that deletes a whole folder: only FluidAudio's cache qualifies.
    private nonisolated static func isModelCacheRoot(_ url: URL) -> Bool {
        url.lastPathComponent.lowercased() == "fluidaudio"
            && url.deletingLastPathComponent().lastPathComponent == "Application Support"
    }
}
