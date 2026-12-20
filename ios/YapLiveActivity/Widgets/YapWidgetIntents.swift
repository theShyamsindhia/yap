import AppIntents
import UIKit
import WidgetKit
import YapCore

// The buttons on Yap's widgets that do their work without opening Yap: choosing a
// Catch-Up window, copying, stepping through a range, switching where voice is processed.
//
// These run in the widget extension. What each one does is decided in YapCore
// (`YapSharedStore+Widgets.swift`), where it is unit tested; here it is only carried out.
//
// None of them is offered outside a widget (`isDiscoverable` is off). Their titles and
// descriptions are exported with a build, and a build is turned down when one of them
// names a product or a feature of the platform, so they say "computer" and "this device".

/// Puts text on the clipboard and says whether it got there.
@MainActor
enum YapWidgetClipboard {
    /// `false` when the system did not take it: the count of changes stays as it was. The
    /// clipboard is not read back, which would ask about what another app put there.
    static func copy(_ text: String) -> Bool {
        let board = UIPasteboard.general
        let before = board.changeCount
        board.string = text
        return board.changeCount != before
    }
}

/// The 5m, 10m and 15m pills on Quick Catch-Up.
struct YapWidgetSelectCatchUpWindowIntent: AppIntent {
    static let title: LocalizedStringResource = "Set Catch-Up Window"
    static let description = IntentDescription("Chooses how many minutes the Quick Catch-Up widget looks back.")
    static let isDiscoverable: Bool = false
    static let openAppWhenRun: Bool = false

    @Parameter(title: "Minutes", default: 10)
    var minutes: Int

    init() {}

    init(minutes: Int) {
        self.minutes = minutes
    }

    func perform() async throws -> some IntentResult {
        YapSharedStore.shared.selectWidgetCatchUpWindow(minutes: minutes)
        WidgetCenter.shared.reloadTimelines(ofKind: YapWidgetKind.catchUp)
        return .result()
    }
}

/// "Copy" on Quick Catch-Up.
struct YapWidgetCopyCatchUpIntent: AppIntent {
    static let title: LocalizedStringResource = "Copy Catch-Up"
    static let description = IntentDescription("Copies the Quick Catch-Up summary on the widget to the clipboard.")
    static let isDiscoverable: Bool = false
    static let openAppWhenRun: Bool = false

    @Parameter(title: "Minutes", default: 10)
    var minutes: Int

    @Parameter(title: "Include Visual Notes", default: true)
    var includeVisualNotes: Bool

    init() {}

    init(minutes: Int, includeVisualNotes: Bool = true) {
        self.minutes = minutes
        self.includeVisualNotes = includeVisualNotes
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        let store = YapSharedStore.shared
        // Asked again now: the widget may have been drawn before Privacy Lock went on.
        guard !store.loadPrivacyLockEnabled() else { return .result() }
        guard let text = store.widgetCatchUpCopyText(minutes: minutes, includeVisualNotes: includeVisualNotes),
              YapWidgetClipboard.copy(text) else { return .result() }
        store.noteWidgetCopy(targetKey: YapWidgetCopyFeedback.catchUpKey)
        WidgetCenter.shared.reloadTimelines(ofKind: YapWidgetKind.catchUp)
        return .result()
    }
}

/// "Copy" on Recent Dictations, for one dictation.
struct YapWidgetCopyDictationIntent: AppIntent {
    static let title: LocalizedStringResource = "Copy Dictation"
    static let description = IntentDescription("Copies a dictation shown on the widget to the clipboard.")
    static let isDiscoverable: Bool = false
    static let openAppWhenRun: Bool = false

    @Parameter(title: "Dictation")
    var dictationID: String

    init() {}

    init(dictationID: UUID) {
        self.dictationID = dictationID.uuidString
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        let store = YapSharedStore.shared
        // Asked again now: the widget may have been drawn before Privacy Lock went on.
        guard !store.loadPrivacyLockEnabled() else { return .result() }
        guard let id = UUID(uuidString: dictationID),
              let text = store.widgetDictationCopyText(id: id),
              YapWidgetClipboard.copy(text) else { return .result() }
        store.noteWidgetCopy(targetKey: YapWidgetCopyFeedback.dictationKey(id))
        WidgetCenter.shared.reloadTimelines(ofKind: YapWidgetKind.dictation)
        return .result()
    }
}

/// The range pill on Voice Rhythm: today, then seven days, then thirty.
struct YapWidgetSelectStatsWindowIntent: AppIntent {
    static let title: LocalizedStringResource = "Change Voice Rhythm Range"
    static let description = IntentDescription("Steps the Voice Rhythm widget through today, the last 7 days and the last 30 days.")
    static let isDiscoverable: Bool = false
    static let openAppWhenRun: Bool = false

    func perform() async throws -> some IntentResult {
        YapSharedStore.shared.cycleWidgetStatsWindow()
        WidgetCenter.shared.reloadTimelines(ofKind: YapWidgetKind.stats)
        return .result()
    }
}

/// The route button on Compute & Sync.
struct YapWidgetCycleComputeModeIntent: AppIntent {
    static let title: LocalizedStringResource = "Switch Voice Processing"
    static let description = IntentDescription("Switches voice processing between automatic, which uses a paired computer when one is in reach, and this device only.")
    static let isDiscoverable: Bool = false
    static let openAppWhenRun: Bool = false

    func perform() async throws -> some IntentResult {
        // Saving the choice also tells Yap, when it is running, that the store changed.
        YapSharedStore.shared.toggleWidgetComputeRoute()
        WidgetCenter.shared.reloadTimelines(ofKind: YapWidgetKind.compute)
        WidgetCenter.shared.reloadTimelines(ofKind: YapWidgetKind.launchpad)
        return .result()
    }
}
