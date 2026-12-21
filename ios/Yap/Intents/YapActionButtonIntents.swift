import AppIntents
import Foundation
import YapCore

/// Hands the App Intents that open Yap over to the running app. `openAppWhenRun` brings Yap
/// forward first, so by the time `perform()` runs the app model can take the microphone.
///
/// `YapQuickDictateIntent`, the one that records from the Dynamic Island without opening
/// Yap, lives in `Shared/YapLiveActivityAttributes.swift`: the Yap Dictate control in the
/// widget extension needs it too. So do `YapToggleAmbientIntent` and
/// `YapToggleMeetingIntent`, which never open Yap either.
@MainActor
final class YapIntentRouter {
    static let shared = YapIntentRouter()

    enum Request: Equatable {
        case quickDictate
        case catchUp(YapCatchUpWindow?)
    }

    private weak var model: YapAppModel?
    private var pending: Request?

    private init() {}

    /// Called once the app model exists. Delivers a request that arrived during a cold launch.
    func attach(_ model: YapAppModel) {
        self.model = model
        if let pending {
            self.pending = nil
            deliver(pending, to: model)
        }
    }

    func handle(_ request: Request) {
        switch request {
        case .quickDictate:
            yapLog(.app, "intent.open_dictation", ["has_model": model != nil])
        case .catchUp(let window):
            yapLog(.app, "intent.catch_up", ["window": window?.minutes, "has_model": model != nil])
        }
        if let model {
            deliver(request, to: model)
        } else {
            pending = request
        }
    }

    private func deliver(_ request: Request, to model: YapAppModel) {
        switch request {
        case .quickDictate:
            model.beginQuickDictate()
        case .catchUp(let window):
            model.showCatchUp(window: window)
        }
    }
}

/// "Open Yap Dictation Screen": the same dictation, for anyone who would rather see Yap's
/// full-screen listening sheet than the Dynamic Island.
struct YapOpenDictationScreenIntent: AppIntent {
    static let title: LocalizedStringResource = "Open Yap Dictation Screen"
    static let description = IntentDescription(
        "Opens Yap and starts listening on its dictation screen. The cleaned-up text is copied, saved to history, and pasted on your paired computer when it's in reach.",
        categoryName: "Dictation"
    )
    static let openAppWhenRun: Bool = true

    @MainActor
    func perform() async throws -> some IntentResult {
        YapIntentRouter.shared.handle(.quickDictate)
        return .result()
    }
}

enum YapCatchUpWindowOption: Int, AppEnum {
    case five = 5
    case ten = 10
    case fifteen = 15

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Catch-Up Window"
    static let caseDisplayRepresentations: [YapCatchUpWindowOption: DisplayRepresentation] = [
        .five: "Last 5 minutes",
        .ten: "Last 10 minutes",
        .fifteen: "Last 15 minutes"
    ]

    var window: YapCatchUpWindow? {
        YapCatchUpWindow(rawValue: rawValue)
    }
}

/// "Yap Quick Catch-Up": opens the summary of what was just said.
struct YapQuickCatchUpIntent: AppIntent {
    static let title: LocalizedStringResource = "Yap Quick Catch-Up"
    static let description = IntentDescription(
        "Shows a short summary of the last few minutes of conversation captured by Yap.",
        categoryName: "Catch-Up"
    )
    static let openAppWhenRun: Bool = true

    @Parameter(title: "Window")
    var window: YapCatchUpWindowOption?

    static var parameterSummary: some ParameterSummary {
        Summary("Catch up on \(\.$window)")
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        YapIntentRouter.shared.handle(.catchUp(window?.window))
        return .result()
    }
}

/// Makes the intents show up without any setup: in Shortcuts, Spotlight, Siri, and under
/// Settings → Action Button → Shortcut.
struct YapAppShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: YapQuickDictateIntent(),
            phrases: [
                "Dictate with \(.applicationName)",
                "Quick Dictate with \(.applicationName)",
                "Dictate and copy with \(.applicationName)"
            ],
            shortTitle: "Dictate & Copy",
            systemImageName: "waveform"
        )
        AppShortcut(
            intent: YapOpenDictationScreenIntent(),
            phrases: [
                "Open \(.applicationName) dictation screen",
                "Open \(.applicationName) dictation"
            ],
            shortTitle: "Dictation Screen",
            systemImageName: "mic.fill"
        )
        AppShortcut(
            intent: YapQuickCatchUpIntent(),
            phrases: [
                "\(.applicationName) Quick Catch-Up",
                "Catch me up with \(.applicationName)"
            ],
            shortTitle: "Quick Catch-Up",
            systemImageName: "sparkles"
        )
        // Both run in the background with only a Live Activity showing. The phrases
        // take the action as it is named in the picker: "Toggle", "Start" or "Stop".
        AppShortcut(
            intent: YapToggleAmbientIntent(),
            phrases: [
                "\(\.$action) Ambient Listening with \(.applicationName)",
                "\(\.$action) \(.applicationName) Ambient Listening",
                "Ambient Listening with \(.applicationName)"
            ],
            shortTitle: "Ambient Listening",
            systemImageName: "waveform.circle"
        )
        AppShortcut(
            intent: YapToggleMeetingIntent(),
            phrases: [
                "\(\.$action) Meeting Notes with \(.applicationName)",
                "\(\.$action) \(.applicationName) Meeting Notes",
                "Meeting Notes with \(.applicationName)"
            ],
            shortTitle: "Meeting Notes",
            systemImageName: "record.circle"
        )
        AppShortcut(
            intent: YapCaptureVisualNoteIntent(),
            phrases: [
                "Capture a visual note with \(.applicationName)",
                "Snap a whiteboard with \(.applicationName)",
                "Open \(.applicationName) camera"
            ],
            shortTitle: "Snap Whiteboard",
            systemImageName: "camera"
        )
    }

    static let shortcutTileColor: ShortcutTileColor = .orange
}
