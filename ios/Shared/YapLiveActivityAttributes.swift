import ActivityKit
import AppIntents
import Foundation
import YapCore

// Compiled into both Yap and the YapLiveActivity widget extension. Nothing here may
// import FluidAudio or CoreML: the extension has to stay small.

/// The Live Activity shown while Ambient Listening, a meeting recording or the keyboard
/// voice bridge is running, and for an Action Button dictation from start to result.
struct YapLiveActivityAttributes: ActivityAttributes {
    typealias Mode = YapLiveSessionMode

    struct ContentState: Codable, Hashable {
        var mode: YapLiveSessionMode
        var startedAt: Date
        var isPaused: Bool
        var turnCount: Int
        var latestSpeaker: String?
        var latestSnippet: String?
        var isListening: Bool
        /// Privacy Lock was on when this state was built; `latestSnippet` is then the lock text.
        var isPrivacyLocked: Bool
        /// Moments marked during this session.
        var bookmarkCount: Int
        /// Where a dictation went. Only set in `.completed`.
        var completion: YapDictationCompletion?

        init(
            mode: YapLiveSessionMode,
            startedAt: Date,
            isPaused: Bool = false,
            turnCount: Int = 0,
            latestSpeaker: String? = nil,
            latestSnippet: String? = nil,
            isListening: Bool = true,
            isPrivacyLocked: Bool = false,
            bookmarkCount: Int = 0,
            completion: YapDictationCompletion? = nil
        ) {
            self.mode = mode
            self.startedAt = startedAt
            self.isPaused = isPaused
            self.turnCount = turnCount
            self.latestSpeaker = latestSpeaker
            self.latestSnippet = latestSnippet
            self.isListening = isListening
            self.isPrivacyLocked = isPrivacyLocked
            self.bookmarkCount = bookmarkCount
            self.completion = completion
        }

        /// Builds the state ActivityKit stores. The spoken line goes through
        /// `YapLiveActivityLine` first, so with Privacy Lock on no words reach the system.
        init(_ snapshot: YapLiveSessionSnapshot, bookmarkCount: Int = 0) {
            let line = YapLiveActivityLine(snapshot)
            self.init(
                mode: snapshot.mode,
                startedAt: snapshot.startedAt,
                isPaused: snapshot.isPaused,
                turnCount: snapshot.turnCount,
                latestSpeaker: line.speaker,
                latestSnippet: line.snippet,
                isListening: snapshot.isListening,
                isPrivacyLocked: line.isRedacted,
                bookmarkCount: bookmarkCount,
                completion: snapshot.completion
            )
        }

        /// What the body line shows.
        var bodyText: String {
            if mode == .dictating, !isListening, !isPrivacyLocked {
                // Stopped; the words are being cleaned up and delivered.
                return latestSnippet ?? "Cleaning up…"
            }
            if mode == .completed, completion?.isSuccess == false {
                return completion?.detail ?? ""
            }
            return YapLiveActivityLine(
                speaker: latestSpeaker,
                text: latestSnippet,
                privacyLockEnabled: isPrivacyLocked,
                keepsTail: mode == .dictating
            )
            .displayText(mode: mode, isPaused: isPaused)
        }

        /// The header: the mode's name, or what is happening to a dictation.
        var titleText: String {
            switch mode {
            case .dictating:
                return isListening ? mode.displayName : "Cleaning Up"
            case .completed:
                return completion?.title ?? mode.displayName
            case .ambient, .meeting, .voiceBridge:
                return mode.displayName
            }
        }

        var titleSymbolName: String {
            mode == .completed ? (completion?.symbolName ?? mode.symbolName) : mode.symbolName
        }

        /// The red dot is only shown while a capture is actually taking audio in. The keyboard
        /// voice bridge never shows it: standing by must not look like Ambient recording.
        var showsLiveDot: Bool {
            isListening && !isPaused && mode != .voiceBridge
        }
    }

    /// Identifies the app launch that started the activity.
    var launchId: String
}

// MARK: - Buttons

/// Runs the Live Activity's buttons. `LiveActivityIntent`s execute inside the Yap app
/// process, so the handler the app installs here reaches the running session directly.
@MainActor
final class YapLiveActivityActionCenter {
    static let shared = YapLiveActivityActionCenter()

    /// Installed by the app once its model exists.
    var handler: ((YapLiveActivityAction) -> Void)?
    /// Starts a Dynamic Island dictation, or finishes the one that is running. Returns once
    /// the microphone and the Live Activity are up, which is what lets iOS keep recording.
    var dictationToggle: (() async -> Void)?

    private init() {}

    func toggleDictation() async {
        await dictationToggle?()
    }

    func perform(_ action: YapLiveActivityAction) async {
        if let handler {
            handler(action)
            return
        }
        // Yap was relaunched in the background just for this button, so no session is
        // running any more. Keep the mark, and clear away the activity that outlived it.
        switch action {
        case .markMoment:
            YapSharedStore.shared.appendBookmark(YapMomentBookmark())
        case .stopSession, .finishDictation, .cancelDictation:
            for activity in Activity<YapLiveActivityAttributes>.activities {
                await activity.end(nil, dismissalPolicy: .immediate)
            }
        case .catchUp:
            break
        }
    }
}

/// "Mark": drops a timestamped bookmark into the running Ambient or Meeting session.
struct YapMarkMomentIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Mark Moment"
    static let description = IntentDescription("Bookmarks this moment in the conversation Yap is capturing.")
    static let isDiscoverable: Bool = false

    @MainActor
    func perform() async throws -> some IntentResult {
        await YapLiveActivityActionCenter.shared.perform(.markMoment)
        return .result()
    }
}

/// "Stop": ends the session the Live Activity is showing.
struct YapStopSessionIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Stop Yap Session"
    static let description = IntentDescription("Stops Ambient Listening, the meeting recording or the keyboard voice bridge.")
    static let isDiscoverable: Bool = false

    @MainActor
    func perform() async throws -> some IntentResult {
        await YapLiveActivityActionCenter.shared.perform(.stopSession)
        return .result()
    }
}

// MARK: - Dictation in the Dynamic Island

/// "Dictate & Copy with Yap": the Action Button, the Yap Dictate control and the Shortcuts
/// action. The first press starts recording in the background with only the Dynamic Island
/// showing; a second press (or Done, or a pause) cleans the text up, copies it, saves it to
/// history and pastes it on the paired Mac.
///
/// App Store Connect rejects a build (ITMS-90626) when an App Intent's title or description
/// names an Apple product such as the Mac, so these say "your paired computer".
///
/// Compiled into the widget extension as well, because the control there names it as its
/// action. iOS runs `perform()` in the Yap app process: that is what `LiveActivityIntent`
/// and `AudioRecordingIntent` (below) ask for.
struct YapQuickDictateIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Dictate & Copy with Yap"
    static let description = IntentDescription(
        "Listens in the Dynamic Island without opening Yap, cleans up what you said, copies it to the clipboard, saves it to Yap's history, and pastes it on your paired computer when it's in reach. Run it again to finish.",
        categoryName: "Dictation"
    )
    /// Never brings Yap forward: whatever app is on screen stays there.
    static let openAppWhenRun: Bool = false

    @MainActor
    func perform() async throws -> some IntentResult {
        await YapLiveActivityActionCenter.shared.toggleDictation()
        return .result()
    }
}

/// Lets the intent start the microphone while Yap is in the background. iOS keeps the
/// recording going for as long as the Live Activity started in `perform()` is showing.
@available(iOS 18.0, *)
extension YapQuickDictateIntent: AudioRecordingIntent {}

/// "Done" on the dictation Live Activity.
struct FinishDictationLiveIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Finish Dictation"
    static let description = IntentDescription("Finishes the dictation Yap is recording and copies the text.")
    static let isDiscoverable: Bool = false

    @MainActor
    func perform() async throws -> some IntentResult {
        await YapLiveActivityActionCenter.shared.perform(.finishDictation)
        return .result()
    }
}

/// "Cancel" on the dictation Live Activity: nothing is kept.
struct CancelDictationLiveIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Cancel Dictation"
    static let description = IntentDescription("Stops the dictation Yap is recording and discards it.")
    static let isDiscoverable: Bool = false

    @MainActor
    func perform() async throws -> some IntentResult {
        await YapLiveActivityActionCenter.shared.perform(.cancelDictation)
        return .result()
    }
}
