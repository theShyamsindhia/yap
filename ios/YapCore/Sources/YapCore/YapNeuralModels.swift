import Foundation

/// The Core ML models that ship inside Yap.app, next to the speech models that are
/// downloaded. The same three Yap for Mac bundles.
///
/// They are copied into the app at build time (the "Bundle Yap Core ML Models" build phase)
/// and are never in git. A build made without them still works: each stage that needs a
/// model reports `Unavailable` and is skipped.
public enum YapBundledModel: String, CaseIterable, Identifiable, Sendable {
    /// Stage 2: fillers, punctuation, paragraphs and spoken quotes.
    case formatter
    /// Stage 3: an abandoned first sentence.
    case repair
    /// Sounds heard during Ambient Listening and meetings.
    case soundTagger

    public var id: String { rawValue }

    /// The folder inside Yap.app's resources.
    public var directoryName: String {
        switch self {
        case .formatter: return "yap-formatter-65m-coreml"
        case .repair: return "yap-repair-22m-coreml"
        case .soundTagger: return "yap-sound-tagger-coreml"
        }
    }

    public var modelFileName: String {
        switch self {
        case .formatter: return "YapFormatter.mlmodelc"
        case .repair: return "YapRepair.mlmodelc"
        case .soundTagger: return "YapSoundTagger.mlmodelc"
        }
    }

    /// What has to be in the folder, besides the model, for it to be usable.
    public var companionFileNames: [String] {
        switch self {
        case .formatter, .repair: return ["vocab.txt"]
        case .soundTagger: return ["labels.json"]
        }
    }

    public var displayName: String {
        switch self {
        case .formatter: return "Neural Formatter"
        case .repair: return "Self-Correction Repair"
        case .soundTagger: return "Sound Event Tagger"
        }
    }

    /// The model's own name, as Yap for Mac shows it.
    public var modelName: String {
        switch self {
        case .formatter: return "YapFormatter-65M"
        case .repair: return "YapRepair-22M"
        case .soundTagger: return "CED-Tiny"
        }
    }

    public var summary: String {
        switch self {
        case .formatter: return "Removes fillers and adds punctuation and paragraphs"
        case .repair: return "Drops a sentence you started over"
        case .soundTagger: return "Hears laughter, doorbells, alarms and more"
        }
    }

    /// Size in the app, for when the folder cannot be measured.
    public var approxBytes: Int64 {
        switch self {
        case .formatter: return 64 * YapByteSize.megabyte
        case .repair: return 22 * YapByteSize.megabyte
        case .soundTagger: return 11 * YapByteSize.megabyte
        }
    }

    /// Whether everything the model needs is in `resources` (Yap.app's resource folder).
    public func isBundled(in resources: URL?, fileManager: FileManager = .default) -> Bool {
        guard let directory = resources?.appendingPathComponent(directoryName, isDirectory: true) else {
            return false
        }
        let needed = [modelFileName] + companionFileNames
        return needed.allSatisfy { fileManager.fileExists(atPath: directory.appendingPathComponent($0).path) }
    }
}

/// One row of Settings → Speech Models → On-Device Neural Pipeline.
public struct YapNeuralEngineStatus: Equatable, Identifiable, Sendable {
    public enum State: Equatable, Sendable {
        /// In the app and in use.
        case active
        /// In the app, switched off in Settings.
        case off
        /// Not in this build of the app, or not on this iPhone.
        case unavailable
    }

    public var id: String
    public var title: String
    /// The model's name, shown under the title: "YapFormatter-65M".
    public var modelName: String?
    public var summary: String
    /// "Bundled · 64 MB · Active".
    public var detail: String
    public var state: State

    public init(id: String, title: String, modelName: String?, summary: String, detail: String, state: State) {
        self.id = id
        self.title = title
        self.modelName = modelName
        self.summary = summary
        self.detail = detail
        self.state = state
    }

    /// The row for a bundled Core ML model.
    public static func bundled(
        _ model: YapBundledModel,
        isBundled: Bool,
        measuredBytes: Int64?,
        isEnabled: Bool
    ) -> YapNeuralEngineStatus {
        guard isBundled else {
            return YapNeuralEngineStatus(
                id: model.rawValue,
                title: model.displayName,
                modelName: model.modelName,
                summary: model.summary,
                detail: "Unavailable",
                state: .unavailable
            )
        }
        let bytes = (measuredBytes ?? 0) > 0 ? measuredBytes ?? model.approxBytes : model.approxBytes
        return YapNeuralEngineStatus(
            id: model.rawValue,
            title: model.displayName,
            modelName: model.modelName,
            summary: model.summary,
            detail: "Bundled · \(YapByteSize.format(bytes)) · \(isEnabled ? "Active" : "Off")",
            state: isEnabled ? .active : .off
        )
    }
}

/// Whether Apple's on-device language model can polish dictations on this iPhone. Mirrors
/// `SystemLanguageModel.Availability` without needing FoundationModels to say it.
public enum YapLanguageModelAvailability: Equatable, Sendable {
    case available
    /// This iPhone cannot run Apple Intelligence.
    case deviceNotEligible
    /// Apple Intelligence is switched off in Settings.
    case notEnabled
    /// The model is still downloading or getting ready.
    case modelNotReady
    /// This version of iOS has no on-device language model.
    case unsupportedOS
    case unknown

    public var isAvailable: Bool {
        self == .available
    }

    /// What Settings shows next to "AI Dictation Polish".
    public func detail(isEnabled: Bool) -> String {
        switch self {
        case .available:
            return "Apple Intelligence · On-device · \(isEnabled ? "Active" : "Off")"
        case .deviceNotEligible:
            return "Not supported on this iPhone"
        case .notEnabled:
            return "Turn on Apple Intelligence in Settings"
        case .modelNotReady:
            return "Apple Intelligence is getting ready"
        case .unsupportedOS:
            return "Needs iOS 26 or later"
        case .unknown:
            return "Unavailable"
        }
    }

    public func state(isEnabled: Bool) -> YapNeuralEngineStatus.State {
        guard isAvailable else { return .unavailable }
        return isEnabled ? .active : .off
    }

    /// Short word for the diagnostic log.
    public var logValue: String {
        switch self {
        case .available: return "available"
        case .deviceNotEligible: return "device_not_eligible"
        case .notEnabled: return "not_enabled"
        case .modelNotReady: return "model_not_ready"
        case .unsupportedOS: return "unsupported_os"
        case .unknown: return "unknown"
        }
    }
}
