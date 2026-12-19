import ActivityKit
import AppIntents
import Foundation
import YapCore

// Compiled into both Yap and the YapLiveActivity widget extension. Nothing here may
// import FluidAudio or CoreML: the extension has to stay small.

/// The Live Activity shown while Ambient Listening, a meeting recording or the keyboard
/// voice bridge is running.
struct YapLiveActivityAttributes: ActivityAttributes {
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

        init(
            mode: YapLiveSessionMode,
            startedAt: Date,
            isPaused: Bool = false,
            turnCount: Int = 0,
            latestSpeaker: String? = nil,
            latestSnippet: String? = nil,
            isListening: Bool = true,
            isPrivacyLocked: Bool = false,
            bookmarkCount: Int = 0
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
                bookmarkCount: bookmarkCount
            )
        }

        /// What the body line shows.
        var bodyText: String {
            YapLiveActivityLine(speaker: latestSpeaker, text: latestSnippet, privacyLockEnabled: isPrivacyLocked)
                .displayText(mode: mode, isPaused: isPaused)
        }

        /// The red dot is only shown while audio is actually being taken in.
        var showsLiveDot: Bool {
            isListening && !isPaused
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

    private init() {}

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
        case .stopSession:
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
