import Foundation

// Model Storage & Tiers: which on-device speech packs Yap keeps on this iPhone.
// Tiers are cumulative (Core ⊂ Smart ⊂ Studio). Everything here is pure so the
// recommendation and the storage bar can be unit tested without a device.

/// One downloadable pack of cached Core ML weights.
public enum YapModelComponent: String, Codable, CaseIterable, Identifiable, Sendable {
    /// Parakeet v3 speech recognition (FluidAudio).
    case parakeet
    /// Speaker segmentation and voice embeddings, for telling speakers apart.
    case speakers
    /// Voice activity detection, for skipping silence in long captures.
    case voiceActivity

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .parakeet: return "Parakeet Speech"
        case .speakers: return "Speaker Separation"
        case .voiceActivity: return "Voice Detection"
        }
    }

    /// The first tier that includes this pack.
    public var tier: YapModelTier {
        switch self {
        case .parakeet: return .smart
        case .speakers, .voiceActivity: return .studio
        }
    }

    /// Size on disk once downloaded and compiled, rounded up from what FluidAudio 0.18.7
    /// actually caches (Parakeet v3 493 MB, speaker models 13 MB, Silero VAD 1 MB).
    public var approxBytes: Int64 {
        switch self {
        case .parakeet: return 500 * YapByteSize.megabyte
        case .speakers: return 18 * YapByteSize.megabyte
        case .voiceActivity: return 2 * YapByteSize.megabyte
        }
    }
}

public enum YapModelTier: String, Codable, CaseIterable, Identifiable, Comparable, Sendable {
    /// Apple's on-device recognizer and Yap's rule formatter. Nothing to download.
    case core
    /// Adds Parakeet Core ML speech recognition.
    case smart
    /// Adds speaker separation and voice detection for Ambient and Meeting capture.
    case studio

    public var id: String { rawValue }

    public var rank: Int {
        switch self {
        case .core: return 0
        case .smart: return 1
        case .studio: return 2
        }
    }

    public static func < (lhs: YapModelTier, rhs: YapModelTier) -> Bool {
        lhs.rank < rhs.rank
    }

    public var displayName: String {
        switch self {
        case .core: return "Core"
        case .smart: return "Smart"
        case .studio: return "Studio"
        }
    }

    public var summary: String {
        switch self {
        case .core:
            return "Apple on-device speech and Yap's formatter. Instant, on every iPhone."
        case .smart:
            return "Parakeet speech recognition, local formatting and Apple Intelligence Catch-Up."
        case .studio:
            return "Parakeet plus speaker separation and voice detection for Ambient and Meetings."
        }
    }

    /// Every pack this tier keeps on disk.
    public var components: [YapModelComponent] {
        YapModelComponent.allCases.filter { $0.tier <= self }
    }

    /// Packs a lower tier does not need; removed when trimming down to this tier.
    public var componentsAbove: [YapModelComponent] {
        YapModelComponent.allCases.filter { $0.tier > self }
    }

    /// Estimated size on disk of everything in this tier.
    public var approxBytes: Int64 {
        components.reduce(0) { $0 + $1.approxBytes }
    }

    /// "No download", "About 500 MB", "About 520 MB".
    public var sizeLabel: String {
        approxBytes == 0 ? "No download" : "About \(YapByteSize.format(approxBytes))"
    }

    /// The speech engine dictation uses on this tier.
    public var speechEngine: YapSpeechEngine {
        self == .core ? .appleOnDevice : .parakeetLocal
    }

    /// The tier a speech engine implies, for settings saved before tiers existed.
    public init(engine: YapSpeechEngine) {
        self = engine == .appleOnDevice ? .core : .smart
    }

    /// The tier dictation is really running on: the one that was chosen, unless its packs
    /// are not all on this iPhone yet. Choosing Studio does not make it Studio until the
    /// download has finished.
    public static func active(selected: YapModelTier, installed: YapModelTier) -> YapModelTier {
        min(selected, installed)
    }

    // MARK: Recommendation

    /// Free space kept clear on top of a download, so installing never fills the disk.
    public static let installHeadroomBytes: Int64 = 500 * YapByteSize.megabyte

    /// Under 6 GB of memory or under 2 GB free: Core. 8 GB of memory with 3 GB free: Studio.
    /// Everything in between: Smart.
    public static func recommendTier(ramGB: Double, freeGB: Double) -> YapModelTier {
        if ramGB < 6 || freeGB < 2 { return .core }
        if ramGB >= 8 && freeGB >= 3 { return .studio }
        return .smart
    }

    /// iPhones report a little less memory than they are sold with (a 6 GB phone reports
    /// about 5.6 GB), so the reported figure is rounded up to the size it was sold as.
    public static func nominalRAMGB(physicalMemoryBytes: UInt64) -> Double {
        let gib = Double(physicalMemoryBytes) / Double(YapByteSize.gibibyte)
        let sizes: [Double] = [1, 2, 3, 4, 6, 8, 12, 16, 24, 32, 48, 64, 96, 128]
        for size in sizes where gib <= size + 0.05 {
            // Only round up across a small gap; 4.5 GiB is not a 6 GB phone.
            return size - gib <= size * 0.14 ? size : gib.rounded(.down)
        }
        return gib.rounded()
    }
}

public struct YapModelRecommendation: Equatable, Sendable {
    public var tier: YapModelTier
    public var ramGB: Double
    public var freeGB: Double

    public init(ramGB: Double, freeGB: Double) {
        self.ramGB = ramGB
        self.freeGB = freeGB
        self.tier = YapModelTier.recommendTier(ramGB: ramGB, freeGB: freeGB)
    }

    public init(physicalMemoryBytes: UInt64, freeBytes: Int64) {
        self.init(
            ramGB: YapModelTier.nominalRAMGB(physicalMemoryBytes: physicalMemoryBytes),
            freeGB: Double(max(0, freeBytes)) / Double(YapByteSize.gigabyte)
        )
    }

    /// Why this tier, in a few words.
    public var reason: String {
        switch tier {
        case .core:
            return freeGB < 2 ? "storage is nearly full" : "fits this iPhone's memory"
        case .smart:
            return ramGB >= 8 ? "free up space for Studio" : "fits this iPhone's memory"
        case .studio:
            return "plenty of memory and space"
        }
    }

    /// "Recommended for this iPhone: Smart · 6 GB memory, 41.2 GB free"
    public var caption: String {
        "Recommended for this iPhone: \(tier.displayName) · \(YapByteSize.wholeGB(ramGB)) GB memory, \(YapByteSize.format(Int64(freeGB * Double(YapByteSize.gigabyte)))) free"
    }
}

/// What installing or keeping a tier means given what is on disk right now.
public struct YapModelTierPlan: Equatable, Sendable {
    public var tier: YapModelTier
    /// Packs of this tier that still have to be downloaded.
    public var missing: [YapModelComponent]
    /// Estimated bytes still to download.
    public var downloadBytes: Int64
    /// Bytes that trimming down to this tier would give back.
    public var reclaimableBytes: Int64
    public var hasEnoughSpace: Bool

    public init(
        tier: YapModelTier,
        installedBytes: [YapModelComponent: Int64],
        installed: Set<YapModelComponent>,
        freeBytes: Int64
    ) {
        self.tier = tier
        self.missing = tier.components.filter { !installed.contains($0) }
        self.downloadBytes = missing.reduce(0) { total, component in
            // A half-finished download only needs the rest.
            total + max(0, component.approxBytes - (installedBytes[component] ?? 0))
        }
        self.reclaimableBytes = tier.componentsAbove.reduce(0) { $0 + max(0, installedBytes[$1] ?? 0) }
        self.hasEnoughSpace = downloadBytes == 0
            || freeBytes >= downloadBytes + YapModelTier.installHeadroomBytes
    }

    public var isInstalled: Bool {
        missing.isEmpty
    }
}

// MARK: - Removing Downloads

/// A group of downloaded packs that can be removed on its own.
public enum YapModelRemoval: String, CaseIterable, Identifiable, Sendable {
    /// Speaker separation and voice detection: what Studio adds to Smart.
    case studioExtras
    /// Parakeet speech recognition.
    case parakeet

    public var id: String { rawValue }

    public var components: [YapModelComponent] {
        switch self {
        case .studioExtras: return [.speakers, .voiceActivity]
        case .parakeet: return [.parakeet]
        }
    }

    public var name: String {
        switch self {
        case .studioExtras: return "Studio Extras"
        case .parakeet: return "Parakeet"
        }
    }

    /// The highest tier that still works once this is gone.
    public var tierAfterRemoval: YapModelTier {
        switch self {
        case .studioExtras: return .smart
        case .parakeet: return .core
        }
    }

    public func bytes(in installedBytes: [YapModelComponent: Int64]) -> Int64 {
        components.reduce(0) { $0 + max(0, installedBytes[$1] ?? 0) }
    }

    /// "Remove Studio Extras · 15 MB", "Remove Parakeet · 493 MB".
    public func title(installedBytes: [YapModelComponent: Int64]) -> String {
        "Remove \(name) · \(YapByteSize.format(bytes(in: installedBytes)))"
    }

    /// What can be removed right now, given what is on disk: anything that would show as
    /// at least 1 MB, the remains of an unfinished download included.
    public static func available(installedBytes: [YapModelComponent: Int64]) -> [YapModelRemoval] {
        allCases.filter { $0.bytes(in: installedBytes) >= YapByteSize.megabyte / 2 }
    }
}

// MARK: - Storage Bar

public struct YapStorageBar: Equatable, Sendable {
    public enum Kind: String, CaseIterable, Sendable {
        /// Model weights Yap has on disk.
        case models
        /// Still to download for the selected tier.
        case pending
        /// Everything else on the iPhone.
        case other
        case free
    }

    public struct Segment: Equatable, Identifiable, Sendable {
        public var kind: Kind
        public var bytes: Int64
        /// Share of the bar's width, `0...1`. All segments add up to 1.
        public var fraction: Double

        public var id: String { kind.rawValue }
    }

    public var segments: [Segment]
    public var totalBytes: Int64

    /// A segment that holds anything is never drawn thinner than this, so a few hundred
    /// megabytes of models stay visible on a 256 GB phone.
    public static let minimumVisibleFraction = 0.02

    /// - Parameters:
    ///   - pendingBytes: download still needed for the selected tier; it comes out of free space.
    public init(modelBytes: Int64, pendingBytes: Int64, freeBytes: Int64, totalBytes: Int64) {
        let models = max(0, modelBytes)
        let free = max(0, freeBytes)
        let pending = min(max(0, pendingBytes), free)
        let total = max(totalBytes, models + free, 1)
        let other = max(0, total - models - free)
        let remainingFree = free - pending

        let raw: [(Kind, Int64)] = [
            (.models, models),
            (.pending, pending),
            (.other, other),
            (.free, remainingFree)
        ]
        self.totalBytes = total
        self.segments = Self.layout(raw, total: total)
    }

    private static func layout(_ raw: [(Kind, Int64)], total: Int64) -> [Segment] {
        var fractions = raw.map { Double($0.1) / Double(total) }
        // Lift small non-empty segments to the minimum, taking the width from the largest one.
        var borrowed = 0.0
        for index in fractions.indices where raw[index].1 > 0 && fractions[index] < minimumVisibleFraction {
            borrowed += minimumVisibleFraction - fractions[index]
            fractions[index] = minimumVisibleFraction
        }
        if borrowed > 0, let largest = fractions.indices.max(by: { fractions[$0] < fractions[$1] }) {
            fractions[largest] = max(0, fractions[largest] - borrowed)
        }
        let sum = fractions.reduce(0, +)
        return raw.enumerated().map { index, entry in
            Segment(kind: entry.0, bytes: entry.1, fraction: sum > 0 ? fractions[index] / sum : 0)
        }
    }

    public func bytes(for kind: Kind) -> Int64 {
        segments.first(where: { $0.kind == kind })?.bytes ?? 0
    }

    /// Segments worth drawing.
    public var visibleSegments: [Segment] {
        segments.filter { $0.bytes > 0 }
    }
}

// MARK: - Byte Formatting

public enum YapByteSize {
    public static let megabyte: Int64 = 1_000_000
    public static let gigabyte: Int64 = 1_000_000_000
    public static let gibibyte: Int64 = 1_073_741_824

    /// Decimal units, as iPhone Storage shows them: "0 MB", "612 MB", "1.2 GB", "128 GB".
    public static func format(_ bytes: Int64) -> String {
        let value = max(0, bytes)
        if value < gigabyte {
            return "\(Int((Double(value) / Double(megabyte)).rounded())) MB"
        }
        let gb = Double(value) / Double(gigabyte)
        if gb >= 100 {
            return "\(Int(gb.rounded())) GB"
        }
        let rounded = (gb * 10).rounded() / 10
        return rounded == rounded.rounded() ? "\(Int(rounded)) GB" : String(format: "%.1f GB", rounded)
    }

    static func wholeGB(_ value: Double) -> String {
        value == value.rounded() ? String(Int(value)) : String(format: "%.1f", value)
    }
}
