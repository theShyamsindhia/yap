import Foundation

// The text side of Yap's Live Activity (Dynamic Island and Lock Screen). The ActivityKit
// types live in the app and widget targets; what they show is decided here so that
// Privacy Lock redaction can be unit tested.

public enum YapLiveSessionMode: String, Codable, CaseIterable, Sendable {
    case ambient
    case meeting
    case voiceBridge

    public var displayName: String {
        switch self {
        case .ambient: return "Ambient"
        case .meeting: return "Meeting"
        case .voiceBridge: return "Voice Ready"
        }
    }

    public var symbolName: String {
        switch self {
        case .ambient: return "waveform"
        case .meeting: return "person.2.wave.2"
        case .voiceBridge: return "keyboard"
        }
    }

    /// Ambient and Meeting sessions collect turns that can be bookmarked and summarized.
    public var capturesTurns: Bool {
        self != .voiceBridge
    }
}

/// What the host app knows about the session it is showing.
public struct YapLiveSessionSnapshot: Equatable, Sendable {
    public var mode: YapLiveSessionMode
    public var startedAt: Date
    public var isPaused: Bool
    public var isListening: Bool
    public var turnCount: Int
    public var latestSpeaker: String?
    public var latestText: String?
    public var privacyLockEnabled: Bool

    public init(
        mode: YapLiveSessionMode,
        startedAt: Date,
        isPaused: Bool = false,
        isListening: Bool = true,
        turnCount: Int = 0,
        latestSpeaker: String? = nil,
        latestText: String? = nil,
        privacyLockEnabled: Bool = false
    ) {
        self.mode = mode
        self.startedAt = startedAt
        self.isPaused = isPaused
        self.isListening = isListening
        self.turnCount = turnCount
        self.latestSpeaker = latestSpeaker
        self.latestText = latestText
        self.privacyLockEnabled = privacyLockEnabled
    }
}

/// The speaker and line a Live Activity may show. Built by the host app *before* anything is
/// handed to ActivityKit, so with Privacy Lock on no spoken words ever leave the app.
public struct YapLiveActivityLine: Equatable, Sendable {
    public var speaker: String?
    public var snippet: String?
    public var isRedacted: Bool

    public static let privacyLockText = "Privacy Lock enabled"
    /// Keeps the activity's content state well inside ActivityKit's 4 KB limit.
    public static let maximumSnippetLength = 140

    public init(speaker: String?, text: String?, privacyLockEnabled: Bool) {
        guard !privacyLockEnabled else {
            self.speaker = nil
            self.snippet = Self.privacyLockText
            self.isRedacted = true
            return
        }
        let trimmedSpeaker = speaker?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.speaker = (trimmedSpeaker?.isEmpty ?? true) ? nil : trimmedSpeaker
        self.snippet = Self.clip(text)
        self.isRedacted = false
    }

    public init(_ snapshot: YapLiveSessionSnapshot) {
        self.init(
            speaker: snapshot.latestSpeaker,
            text: snapshot.latestText,
            privacyLockEnabled: snapshot.privacyLockEnabled
        )
    }

    /// One line, whitespace collapsed, cut at a word boundary with an ellipsis.
    static func clip(_ text: String?) -> String? {
        guard let text else { return nil }
        let collapsed = text
            .split(whereSeparator: { $0.isWhitespace || $0.isNewline })
            .joined(separator: " ")
        guard !collapsed.isEmpty else { return nil }
        guard collapsed.count > maximumSnippetLength else { return collapsed }
        let head = collapsed.prefix(maximumSnippetLength - 1)
        let cut = head.lastIndex(of: " ").map { head[..<$0] } ?? head
        return String(cut).trimmingCharacters(in: .punctuationCharacters.union(.whitespaces)) + "…"
    }

    /// "Alex: Privacy Lock zeroes out…", "Privacy Lock enabled", or the idle line for the mode.
    public func displayText(mode: YapLiveSessionMode, isPaused: Bool = false) -> String {
        if isRedacted {
            return Self.privacyLockText
        }
        if let snippet {
            if let speaker {
                return "\(speaker): \(snippet)"
            }
            return snippet
        }
        if isPaused {
            return "Paused"
        }
        switch mode {
        case .ambient: return "Listening for conversation"
        case .meeting: return "Recording this meeting"
        case .voiceBridge: return "Yap Keyboard can dictate in any app"
        }
    }
}

public enum YapLiveActivityFormat {
    /// "No turns", "1 turn", "12 turns".
    public static func turnCount(_ count: Int) -> String {
        switch count {
        case ..<1: return "No turns"
        case 1: return "1 turn"
        default: return "\(count) turns"
        }
    }

    /// The count next to the timer: turns for Ambient and Meeting, dictations for the voice bridge.
    public static func countLabel(_ count: Int, mode: YapLiveSessionMode) -> String {
        guard mode == .voiceBridge else { return turnCount(count) }
        switch count {
        case ..<1: return "Ready"
        case 1: return "1 dictation"
        default: return "\(count) dictations"
        }
    }

    /// Which session the Live Activity shows when several are running. A meeting is the
    /// most specific, then Ambient, then the keyboard voice bridge.
    public static func activeMode(
        isMeetingActive: Bool,
        isAmbientListening: Bool,
        isVoiceBridgeOn: Bool
    ) -> YapLiveSessionMode? {
        if isMeetingActive { return .meeting }
        if isAmbientListening { return .ambient }
        if isVoiceBridgeOn { return .voiceBridge }
        return nil
    }
}

/// The deep links behind the Live Activity's buttons.
public enum YapLiveActivityAction: String, CaseIterable, Sendable {
    case catchUp = "catchup"
    case markMoment = "mark-moment"
    case stopSession = "stop-session"

    public var url: URL {
        URL(string: "yap://\(rawValue)")!
    }

    public init?(url: URL) {
        guard url.scheme?.lowercased() == "yap", let host = url.host?.lowercased() else { return nil }
        self.init(rawValue: host)
    }
}

/// A moment the user marked during Ambient Listening or a meeting.
public struct YapMomentBookmark: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public var timestamp: Date
    public var source: YapTurnSource
    public var sessionId: UUID?
    /// Seconds into the session when the mark was made.
    public var offsetSeconds: Double

    public init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        source: YapTurnSource = .ambient,
        sessionId: UUID? = nil,
        offsetSeconds: Double = 0
    ) {
        self.id = id
        self.timestamp = timestamp
        self.source = source
        self.sessionId = sessionId
        self.offsetSeconds = offsetSeconds
    }

    /// "0:42", "12:05", "1:02:09".
    public var offsetLabel: String {
        let total = max(0, Int(offsetSeconds.rounded(.down)))
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let seconds = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, seconds)
        }
        return String(format: "%d:%02d", minutes, seconds)
    }
}
