import Foundation

// MARK: - Speech & Formatting Models

public enum YapSpeechEngine: String, Codable, CaseIterable, Identifiable, Sendable {
    case parakeetLocal = "parakeet_local"
    case appleOnDevice = "apple_on_device"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .parakeetLocal:
            return "Parakeet Local (FluidAudio)"
        case .appleOnDevice:
            return "Apple On-Device Speech"
        }
    }

    public var shortName: String {
        switch self {
        case .parakeetLocal:
            return "Parakeet ANE"
        case .appleOnDevice:
            return "Apple Speech"
        }
    }

    public var detailSubtitle: String {
        switch self {
        case .parakeetLocal:
            return "Core ML Neural Engine via FluidAudio 0.18.7 · 100% offline"
        case .appleOnDevice:
            return "Built-in iOS on-device recognizer · zero extra model download"
        }
    }
}

public enum YapDictationSource: String, Codable, Sendable {
    case app
    case keyboard
    case simulatorDemo
}

public struct YapDictationItem: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public var rawText: String
    public var formattedText: String
    public var createdAt: Date
    public var durationSeconds: Double
    public var engineUsed: YapSpeechEngine
    public var source: YapDictationSource

    public init(
        id: UUID = UUID(),
        rawText: String,
        formattedText: String,
        createdAt: Date = Date(),
        durationSeconds: Double = 0,
        engineUsed: YapSpeechEngine = .parakeetLocal,
        source: YapDictationSource = .app
    ) {
        self.id = id
        self.rawText = rawText
        self.formattedText = formattedText
        self.createdAt = createdAt
        self.durationSeconds = durationSeconds
        self.engineUsed = engineUsed
        self.source = source
    }

    public var wordCount: Int {
        formattedText
            .split(whereSeparator: { $0.isWhitespace || $0.isNewline })
            .count
    }
}

public struct YapFormattingConfig: Codable, Equatable, Sendable {
    public var removeFillerWords: Bool
    public var smartPunctuation: Bool
    public var autoCapitalize: Bool
    public var cleanSelfRepairs: Bool

    public init(
        removeFillerWords: Bool = true,
        smartPunctuation: Bool = true,
        autoCapitalize: Bool = true,
        cleanSelfRepairs: Bool = true
    ) {
        self.removeFillerWords = removeFillerWords
        self.smartPunctuation = smartPunctuation
        self.autoCapitalize = autoCapitalize
        self.cleanSelfRepairs = cleanSelfRepairs
    }
}

public struct YapVocabularyEntry: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public var spokenForm: String
    public var replacement: String

    public init(id: UUID = UUID(), spokenForm: String, replacement: String) {
        self.id = id
        self.spokenForm = spokenForm
        self.replacement = replacement
    }
}

public struct YapSnippet: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public var label: String
    public var trigger: String
    public var expansion: String

    public init(id: UUID = UUID(), label: String, trigger: String, expansion: String) {
        self.id = id
        self.label = label
        self.trigger = trigger
        self.expansion = expansion
    }
}

// MARK: - Ambient, Meetings & Quick Catch-Up Models

public enum YapTurnSource: String, Codable, Sendable {
    case ambient
    case meeting
}

public enum YapSoundTag: String, Codable, CaseIterable, Identifiable, Sendable {
    case decision
    case actionItem
    case question
    case laughter
    case applause
    case music
    case focus

    public var id: String { rawValue }

    public var displayLabel: String {
        switch self {
        case .decision: return "Decision"
        case .actionItem: return "Action"
        case .question: return "Question"
        case .laughter: return "Laughter"
        case .applause: return "Applause"
        case .music: return "Music"
        case .focus: return "Key Point"
        }
    }

    public var symbolName: String {
        switch self {
        case .decision: return "checkmark.seal.fill"
        case .actionItem: return "bolt.fill"
        case .question: return "questionmark.circle.fill"
        case .laughter: return "face.smiling"
        case .applause: return "hands.clap.fill"
        case .music: return "music.note"
        case .focus: return "sparkles"
        }
    }
}

public enum YapMoodTag: String, Codable, CaseIterable, Sendable {
    case focused
    case upbeat
    case calm
    case urgent
    case reflective

    public var displayLabel: String {
        rawValue.capitalized
    }
}

public struct YapTranscriptTurn: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public var speaker: String
    public var text: String
    public var timestamp: Date
    public var source: YapTurnSource
    public var sessionId: UUID?
    public var soundTags: [YapSoundTag]
    public var moodTag: YapMoodTag?

    public init(
        id: UUID = UUID(),
        speaker: String,
        text: String,
        timestamp: Date = Date(),
        source: YapTurnSource = .ambient,
        sessionId: UUID? = nil,
        soundTags: [YapSoundTag] = [],
        moodTag: YapMoodTag? = nil
    ) {
        self.id = id
        self.speaker = speaker
        self.text = text
        self.timestamp = timestamp
        self.source = source
        self.sessionId = sessionId
        self.soundTags = soundTags
        self.moodTag = moodTag
    }
}

public struct YapMeetingSession: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public var title: String
    public var startedAt: Date
    public var endedAt: Date?
    public var isActive: Bool
    public var participants: [String]
    public var notes: String

    public init(
        id: UUID = UUID(),
        title: String,
        startedAt: Date = Date(),
        endedAt: Date? = nil,
        isActive: Bool = true,
        participants: [String] = ["You"],
        notes: String = ""
    ) {
        self.id = id
        self.title = title
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.isActive = isActive
        self.participants = participants
        self.notes = notes
    }
}

public enum YapCatchUpWindow: Int, Codable, CaseIterable, Identifiable, Sendable {
    case fiveMinutes = 5
    case tenMinutes = 10
    case fifteenMinutes = 15

    public var id: Int { rawValue }
    public var minutes: Int { rawValue }
    public var seconds: TimeInterval { TimeInterval(rawValue * 60) }

    public var shortLabel: String {
        "\(rawValue)m"
    }

    public var displayTitle: String {
        "\(rawValue) min"
    }
}

public struct YapCatchUpSummary: Codable, Equatable, Sendable {
    public var window: YapCatchUpWindow
    public var generatedAt: Date
    public var headline: String
    public var bullets: [String]
    public var turnCount: Int
    public var speakerCount: Int
    public var speakers: [String]
    public var timeSpanDescription: String
    public var engineDescription: String
    public var isPrivacyLocked: Bool

    public init(
        window: YapCatchUpWindow,
        generatedAt: Date = Date(),
        headline: String,
        bullets: [String],
        turnCount: Int,
        speakerCount: Int,
        speakers: [String],
        timeSpanDescription: String,
        engineDescription: String,
        isPrivacyLocked: Bool = false
    ) {
        self.window = window
        self.generatedAt = generatedAt
        self.headline = headline
        self.bullets = bullets
        self.turnCount = turnCount
        self.speakerCount = speakerCount
        self.speakers = speakers
        self.timeSpanDescription = timeSpanDescription
        self.engineDescription = engineDescription
        self.isPrivacyLocked = isPrivacyLocked
    }

    public var isEmpty: Bool {
        !isPrivacyLocked && turnCount == 0
    }

    public var shareableText: String {
        if isPrivacyLocked {
            return "Quick Catch-Up (\(window.shortLabel)) is locked."
        }
        guard !bullets.isEmpty else {
            return "No spoken turns captured in the last \(window.displayTitle)."
        }
        let header = "Yap Catch-Up (Last \(window.shortLabel)) · \(headline)"
        let lines = bullets.map { "• \($0)" }.joined(separator: "\n")
        return "\(header)\n\(lines)"
    }
}

// MARK: - Settings

public struct YapSettings: Codable, Equatable, Sendable {
    public var speechEngine: YapSpeechEngine
    public var formatting: YapFormattingConfig
    public var defaultCatchUpWindow: YapCatchUpWindow
    public var privacyLockEnabled: Bool
    public var ambientListeningEnabled: Bool
    public var macCompanionHost: String
    public var macCompanionConnected: Bool
    public var vocabulary: [YapVocabularyEntry]
    public var snippets: [YapSnippet]

    public init(
        speechEngine: YapSpeechEngine = .parakeetLocal,
        formatting: YapFormattingConfig = YapFormattingConfig(),
        defaultCatchUpWindow: YapCatchUpWindow = .tenMinutes,
        privacyLockEnabled: Bool = false,
        ambientListeningEnabled: Bool = false,
        macCompanionHost: String = "mac-studio.tailnet.ts.net",
        macCompanionConnected: Bool = false,
        vocabulary: [YapVocabularyEntry] = YapSettings.defaultVocabulary,
        snippets: [YapSnippet] = YapSettings.defaultSnippets
    ) {
        self.speechEngine = speechEngine
        self.formatting = formatting
        self.defaultCatchUpWindow = defaultCatchUpWindow
        self.privacyLockEnabled = privacyLockEnabled
        self.ambientListeningEnabled = ambientListeningEnabled
        self.macCompanionHost = macCompanionHost
        self.macCompanionConnected = macCompanionConnected
        self.vocabulary = vocabulary
        self.snippets = snippets
    }

    public static let defaultVocabulary: [YapVocabularyEntry] = [
        YapVocabularyEntry(spokenForm: "fluid audio", replacement: "FluidAudio"),
        YapVocabularyEntry(spokenForm: "parakeet", replacement: "Parakeet"),
        YapVocabularyEntry(spokenForm: "tail scale", replacement: "Tailscale"),
        YapVocabularyEntry(spokenForm: "xcode", replacement: "Xcode")
    ]

    public static let defaultSnippets: [YapSnippet] = [
        YapSnippet(
            label: "On my way",
            trigger: "on my way note",
            expansion: "On my way now — should be there in about 10 minutes."
        ),
        YapSnippet(
            label: "Follow-up",
            trigger: "quick follow up",
            expansion: "Thanks for the chat! Here are the next steps we agreed on:"
        ),
        YapSnippet(
            label: "Scheduling",
            trigger: "my availability",
            expansion: "I'm free tomorrow between 10:00 AM and 2:00 PM PT — let me know what works."
        )
    ]
}

// MARK: - Keyboard IPC Bridge Models

public enum YapKeyboardCommandAction: String, Codable, Sendable {
    case startDictation
    case stopDictation
    case insertText
    case triggerCatchUp
    case heartbeat
}

public struct YapKeyboardCommand: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public var action: YapKeyboardCommandAction
    public var payload: String?
    public var windowMinutes: Int?
    public var timestamp: Date

    public init(
        id: UUID = UUID(),
        action: YapKeyboardCommandAction,
        payload: String? = nil,
        windowMinutes: Int? = nil,
        timestamp: Date = Date()
    ) {
        self.id = id
        self.action = action
        self.payload = payload
        self.windowMinutes = windowMinutes
        self.timestamp = timestamp
    }
}

public enum YapKeyboardSessionStatus: String, Codable, Sendable {
    case idle
    case connecting
    case listening
    case processing
    case completed
    case error
}

public struct YapKeyboardSessionState: Codable, Equatable, Sendable {
    public var status: YapKeyboardSessionStatus
    public var partialText: String
    public var finalText: String?
    public var finalTextId: UUID?
    public var audioLevel: Double
    public var errorMessage: String?
    public var engineLabel: String
    public var updatedAt: Date

    public init(
        status: YapKeyboardSessionStatus = .idle,
        partialText: String = "",
        finalText: String? = nil,
        finalTextId: UUID? = nil,
        audioLevel: Double = 0,
        errorMessage: String? = nil,
        engineLabel: String = YapSpeechEngine.parakeetLocal.shortName,
        updatedAt: Date = Date()
    ) {
        self.status = status
        self.partialText = partialText
        self.finalText = finalText
        self.finalTextId = finalTextId
        self.audioLevel = audioLevel
        self.errorMessage = errorMessage
        self.engineLabel = engineLabel
        self.updatedAt = updatedAt
    }
}
