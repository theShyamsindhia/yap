import AppIntents
import Foundation
import YapCore

/// Hands App Intents over to the running app. `openAppWhenRun` brings Yap forward first,
/// so by the time `perform()` runs the app model can take the microphone.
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

/// "Dictate & Copy with Yap": assign it to the Action Button, press, talk, and the cleaned-up
/// text is on the clipboard and in Yap's history, and pasted into the focused field on the
/// paired Mac when Auto-Paste to Mac is on. Pressing again while listening finishes early.
struct YapQuickDictateIntent: AppIntent {
    static let title: LocalizedStringResource = "Dictate & Copy with Yap"
    static let description = IntentDescription(
        "Listens on-device, cleans up what you said, copies it to the clipboard, saves it to Yap's history, and pastes it on your paired computer when it's in reach.",
        categoryName: "Dictation"
    )
    /// Recording has to start in the foreground, so Yap opens straight into its listening sheet.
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

/// Makes both intents show up without any setup: in Shortcuts, Spotlight, Siri, and under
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
            shortTitle: "Quick Dictate",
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
    }

    static let shortcutTileColor: ShortcutTileColor = .orange
}
