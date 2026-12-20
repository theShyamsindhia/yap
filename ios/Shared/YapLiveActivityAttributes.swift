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
        /// The Catch-Up button was pressed: Quick Catch-Up takes the place of the live line.
        var showingCatchUp: Bool
        /// The window the bullets cover: 5, 10 or 15. Zero while the live line is showing.
        var catchUpWindowMinutes: Int
        /// At most three short lines (`YapLiveActivityCatchUp`), so the whole state stays far
        /// below ActivityKit's 4 KB. With Privacy Lock on this is the lock text alone.
        var catchUpBullets: [String]
        /// Seconds until a quiet dictation finishes by itself. Only set in `.dictating`,
        /// for the last few seconds; speaking again clears it.
        var finishCountdown: Int?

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
            completion: YapDictationCompletion? = nil,
            showingCatchUp: Bool = false,
            catchUpWindowMinutes: Int = 0,
            catchUpBullets: [String] = [],
            finishCountdown: Int? = nil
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
            self.showingCatchUp = showingCatchUp
            self.catchUpWindowMinutes = catchUpWindowMinutes
            self.catchUpBullets = catchUpBullets
            self.finishCountdown = finishCountdown
        }

        /// Builds the state ActivityKit stores. The spoken line goes through
        /// `YapLiveActivityLine` first, so with Privacy Lock on no words reach the system;
        /// the same goes for the Catch-Up bullets.
        ///
        /// - Parameter catchUp: set while Quick Catch-Up is showing in place of the live line.
        init(
            _ snapshot: YapLiveSessionSnapshot,
            bookmarkCount: Int = 0,
            catchUp: YapLiveActivityCatchUp? = nil
        ) {
            let line = YapLiveActivityLine(snapshot)
            // Only a session that collects turns has a Catch-Up.
            let shown = snapshot.mode.capturesTurns ? catchUp?.redacted(if: line.isRedacted) : nil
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
                completion: snapshot.completion,
                showingCatchUp: shown != nil,
                catchUpWindowMinutes: shown?.windowMinutes ?? 0,
                catchUpBullets: shown?.bullets ?? [],
                finishCountdown: snapshot.mode == .dictating ? snapshot.finishCountdown : nil
            )
        }

        /// "Finishing in 3…" while a quiet dictation is about to end by itself.
        var countdownText: String? {
            guard mode == .dictating, isListening, let finishCountdown else { return nil }
            return YapIslandDictationTiming.countdownText(finishCountdown)
        }

        /// What Catch-Up shows as one line instead of bullets: the lock text, or that
        /// nothing was heard. `nil` when the live line or the bullets are showing.
        var catchUpNotice: String? {
            guard showingCatchUp else { return nil }
            if isPrivacyLocked {
                return YapLiveActivityLine.privacyLockText
            }
            let empty = YapLiveActivityCatchUp.emptyText(windowMinutes: catchUpWindowMinutes)
            return (catchUpBullets.isEmpty || catchUpBullets == [empty]) ? empty : nil
        }

        /// Catch-Up has bullets to show. Never true with Privacy Lock on.
        var showsCatchUpBullets: Bool {
            showingCatchUp && catchUpNotice == nil
        }

        /// What the body line shows.
        var bodyText: String {
            if let catchUpNotice {
                return catchUpNotice
            }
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

        /// A dictation's result at its smallest: it worked, or it did not.
        var resultMarkSymbolName: String {
            completion?.isSuccess == false ? "xmark" : YapLiveSessionMode.completed.symbolName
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

extension YapLiveActivityAttributes.ContentState {
    /// An activity can outlive the build that started it (an update installed while a
    /// session is running). The fields added since then are read as "not showing", so the
    /// new widget can still draw it and its Stop button still works.
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            mode: try values.decode(YapLiveSessionMode.self, forKey: .mode),
            startedAt: try values.decode(Date.self, forKey: .startedAt),
            isPaused: try values.decode(Bool.self, forKey: .isPaused),
            turnCount: try values.decode(Int.self, forKey: .turnCount),
            latestSpeaker: try values.decodeIfPresent(String.self, forKey: .latestSpeaker),
            latestSnippet: try values.decodeIfPresent(String.self, forKey: .latestSnippet),
            isListening: try values.decode(Bool.self, forKey: .isListening),
            isPrivacyLocked: try values.decode(Bool.self, forKey: .isPrivacyLocked),
            bookmarkCount: try values.decode(Int.self, forKey: .bookmarkCount),
            completion: try values.decodeIfPresent(YapDictationCompletion.self, forKey: .completion),
            showingCatchUp: try values.decodeIfPresent(Bool.self, forKey: .showingCatchUp) ?? false,
            catchUpWindowMinutes: try values.decodeIfPresent(Int.self, forKey: .catchUpWindowMinutes) ?? 0,
            catchUpBullets: try values.decodeIfPresent([String].self, forKey: .catchUpBullets) ?? [],
            finishCountdown: try values.decodeIfPresent(Int.self, forKey: .finishCountdown)
        )
    }
}

// MARK: - Buttons

/// The Yap Dictate control in Control Center, on the Lock Screen and behind the Action
/// Button. Its kind is needed by the app as well, to redraw it when a dictation starts
/// or ends.
enum YapControlKind {
    static let dictate = "com.yap-dictate.ios.control.dictate"
}

/// What became of a press of the Action Button, the Yap Dictate control or the Shortcuts
/// action.
enum YapDictationIntentOutcome: Equatable {
    /// Recording has started and the Live Activity is up.
    case started
    /// The dictation was finished and its text has been delivered.
    case finished
    /// Yap is on screen, so its own listening sheet took over.
    case openedInApp
    /// Nothing to do: asked to stop with nothing running, or to start while already running.
    case unchanged
    /// The microphone could not be started from the background.
    case microphoneUnavailable
    /// Yap had not finished launching.
    case appNotReady

    /// Yap has to come forward to be able to dictate at all.
    var needsForeground: Bool {
        self == .microphoneUnavailable || self == .appNotReady
    }
}

/// Runs the Live Activity's buttons. `LiveActivityIntent`s execute inside the Yap app
/// process, so the handler the app installs here reaches the running session directly.
@MainActor
final class YapLiveActivityActionCenter {
    static let shared = YapLiveActivityActionCenter()

    /// Installed by the app once its model exists. Returns once the Live Activity shows
    /// the result, so a button's effect is on screen by the time its intent finishes.
    var handler: ((YapLiveActivityAction) async -> Void)?
    /// Starts a Dynamic Island dictation, or finishes the one that is running. Starting
    /// returns once the microphone and the Live Activity are up, which is what lets iOS
    /// keep recording. Finishing returns once the text has been delivered: iOS keeps Yap
    /// awake for exactly as long as the intent that called this is running.
    var dictationToggle: (() async -> YapDictationIntentOutcome)?
    /// The same, for a control that says which state it wants.
    var dictationSetter: ((Bool) async -> YapDictationIntentOutcome)?
    /// Starts a dictation on Yap's own listening sheet, once Yap has come forward.
    var foregroundDictation: (() -> Void)?

    private init() {}

    /// iOS can run an intent in a process it has only just launched, before the app has
    /// built its model. Waiting a moment beats answering a button press with nothing.
    private func waitForApp() async -> Bool {
        if dictationToggle != nil { return true }
        let deadline = Date().addingTimeInterval(YapIslandDictationTiming.launchWait)
        while dictationToggle == nil, Date() < deadline {
            try? await Task.sleep(for: .milliseconds(25))
        }
        return dictationToggle != nil
    }

    func toggleDictation() async -> YapDictationIntentOutcome {
        let ready = await waitForApp()
        yapLog(.island, "intent.dictate", ["has_app": ready])
        guard ready, let dictationToggle else { return .appNotReady }
        let outcome = await dictationToggle()
        yapLog(.island, "intent.dictate_done", ["outcome": String(describing: outcome)])
        return outcome
    }

    func setDictation(active: Bool) async -> YapDictationIntentOutcome {
        let ready = await waitForApp()
        yapLog(.island, "intent.set_dictation", ["on": active, "has_app": ready])
        guard ready, let dictationSetter else { return .appNotReady }
        let outcome = await dictationSetter(active)
        yapLog(.island, "intent.dictate_done", ["outcome": String(describing: outcome)])
        return outcome
    }

    /// The microphone could not be had in the background. Brings Yap forward, where it
    /// can, and starts the dictation on its listening sheet. Where iOS will not do that
    /// (or the user says no) the Live Activity is left saying so, and tapping it opens Yap.
    func continueInForegroundIfNeeded<Intent: AppIntent>(
        _ intent: Intent,
        after outcome: YapDictationIntentOutcome
    ) async {
        guard outcome.needsForeground else { return }
        guard #available(iOS 26.0, *) else {
            yapLog(.island, "intent.foreground_unsupported")
            return
        }
        do {
            try await intent.continueInForeground(nil, alwaysConfirm: false)
            yapLog(.island, "intent.foreground", ["has_app": foregroundDictation != nil])
            if await waitForApp() {
                foregroundDictation?()
            }
        } catch {
            yapLog(.island, "intent.foreground_declined", ["code": YapDiagnosticLog.code(for: error)])
        }
    }

    func perform(_ action: YapLiveActivityAction) async {
        yapLog(.island, "intent.action", ["name": action.rawValue, "has_app": handler != nil])
        if let handler {
            await handler(action)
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
        case .catchUp, .liveLine, .startMeeting:
            // These need the session, and it is gone.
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

/// "Catch-Up": shows Quick Catch-Up for the last 5, 10 or 15 minutes right in the Live
/// Activity, in place of the live line. The same button then reads "Live" and goes back.
/// Yap stays closed.
struct YapRefreshCatchUpLiveIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Show Catch-Up"
    static let description = IntentDescription("Shows a short Catch-Up of the conversation Yap is capturing in place of the latest line, or switches back.")
    static let isDiscoverable: Bool = false
    /// Never brings Yap forward: the bullets appear where the button was pressed.
    static let openAppWhenRun: Bool = false

    /// `false` is the "Live" button. Saying which one was pressed, instead of flipping
    /// what is showing, keeps a double tap from undoing itself.
    @Parameter(title: "Show Catch-Up", default: true)
    var showsCatchUp: Bool

    init() {}

    init(showsCatchUp: Bool) {
        self.showsCatchUp = showsCatchUp
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        await YapLiveActivityActionCenter.shared.perform(showsCatchUp ? .catchUp : .liveLine)
        return .result()
    }
}

/// "Meeting" on an Ambient session: starts recording a meeting without opening Yap. The
/// microphone is already running for Ambient Listening and simply carries on.
struct YapStartMeetingLiveIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Start Meeting Recording"
    static let description = IntentDescription("Starts recording a meeting from the Ambient Listening session Yap is running.")
    static let isDiscoverable: Bool = false
    static let openAppWhenRun: Bool = false

    @MainActor
    func perform() async throws -> some IntentResult {
        await YapLiveActivityActionCenter.shared.perform(.startMeeting)
        return .result()
    }
}

/// Keeps the recording going in the background while its Live Activity is showing.
@available(iOS 18.0, *)
extension YapStartMeetingLiveIntent: AudioRecordingIntent {}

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
/// showing; a second press (or Done) cleans the text up, copies it, saves it to history and
/// types it where it is wanted: into the app on screen through Yap Keyboard, or on the
/// paired Mac.
///
/// App Store Connect rejects a build (ITMS-90626) when an App Intent's title or description
/// names an Apple product or feature such as the Mac or the Dynamic Island, so these say
/// "your paired computer" and "a Live Activity".
///
/// Compiled into the widget extension as well, because the control there names it as its
/// action. iOS runs `perform()` in the Yap app process: that is what `LiveActivityIntent`
/// and `AudioRecordingIntent` (below) ask for.
struct YapQuickDictateIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Dictate & Copy with Yap"
    static let description = IntentDescription(
        "Listens in a Live Activity without opening Yap, cleans up what you said, copies it to the clipboard, saves it to Yap's history, and pastes it on your paired computer when it's in reach. Run it again to finish.",
        categoryName: "Dictation"
    )
    /// Never brings Yap forward: whatever app is on screen stays there.
    static let openAppWhenRun: Bool = false

    /// Runs in the background, and may ask to come forward if the microphone cannot be
    /// started there.
    @available(iOS 26.0, *)
    static var supportedModes: IntentModes {
        [.background, .foreground(.dynamic)]
    }

    /// Returns only once a press has done all it was going to do. For the second press
    /// that includes transcribing, cleaning up and delivering the text: iOS keeps Yap
    /// running for as long as this has not returned, and not a moment longer.
    @MainActor
    func perform() async throws -> some IntentResult {
        let center = YapLiveActivityActionCenter.shared
        let outcome = await center.toggleDictation()
        await center.continueInForegroundIfNeeded(self, after: outcome)
        return .result()
    }
}

/// Lets the intent start the microphone while Yap is in the background. iOS keeps the
/// recording going for as long as the Live Activity started in `perform()` is showing.
@available(iOS 18.0, *)
extension YapQuickDictateIntent: AudioRecordingIntent {}

/// What the Yap Dictate control runs: the same dictation, told whether to start or finish
/// so the control can show which of the two it is in.
@available(iOS 18.0, *)
struct YapSetDictationIntent: SetValueIntent, LiveActivityIntent, AudioRecordingIntent {
    static let title: LocalizedStringResource = "Set Yap Dictation"
    static let description = IntentDescription("Starts a Yap dictation in a Live Activity, or finishes the one that is running.")
    static let isDiscoverable: Bool = false
    static let openAppWhenRun: Bool = false

    @available(iOS 26.0, *)
    static var supportedModes: IntentModes {
        [.background, .foreground(.dynamic)]
    }

    /// `true` starts listening; `false` finishes.
    @Parameter(title: "Dictating")
    var value: Bool

    init() {}

    @MainActor
    func perform() async throws -> some IntentResult {
        let center = YapLiveActivityActionCenter.shared
        let outcome = await center.setDictation(active: value)
        await center.continueInForegroundIfNeeded(self, after: outcome)
        return .result()
    }
}

/// "Done" on the dictation Live Activity. Like the second press of the Action Button, it
/// returns once the text has been delivered.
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
