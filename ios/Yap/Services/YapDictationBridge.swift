import Combine
import Foundation
import SwiftUI
import UIKit
import YapCore

enum YapTab: Int, Hashable {
    case dictate = 0
    case ambient = 1
    case keyboard = 2
    case settings = 3
}

/// The Action Button "Dictate & Copy" sheet.
enum YapQuickDictateState: Equatable {
    case listening
    case formatting
    case copied(String)
    case nothingHeard
    case failed(String)
}

/// Central app state and the host side of the keyboard voice bridge
/// (`yap://dictate`, Darwin notifications and the App Group heartbeat).
@MainActor
final class YapAppModel: ObservableObject {
    @Published var selectedTab: YapTab = .dictate
    @Published var history: [YapDictationItem] = []
    @Published var turns: [YapTranscriptTurn] = []
    @Published var meetings: [YapMeetingSession] = []
    @Published var settings: YapSettings = YapSettings()

    // Live Dictation State
    @Published var isDictating: Bool = false
    @Published var livePartialText: String = ""
    @Published var currentRawText: String = ""
    @Published var currentFormattedText: String = ""
    @Published var audioLevel: Double = 0
    @Published var dictationStatusBanner: String? = nil
    @Published private(set) var activeDictationSource: YapDictationSource = .app
    @Published private(set) var activeTrigger: YapDictationTrigger = .tap

    // Ambient & Meeting State
    @Published var isAmbientListening: Bool = false
    @Published var activeMeeting: YapMeetingSession? = nil

    // Quick Catch-Up State
    @Published var selectedCatchUpWindow: YapCatchUpWindow = .tenMinutes
    @Published var catchUpSummary: YapCatchUpSummary
    @Published var isShowingCatchUpSheet: Bool = false

    // Keyboard Voice Bridge State
    @Published var keyboardSession: YapKeyboardSessionState = YapKeyboardSessionState()
    /// End of the keep-warm window; `nil` while the bridge is off.
    @Published private(set) var bridgeWarmUntil: Date?
    /// Yap was opened by the keyboard and the user should head back to their app.
    @Published var showsReturnToAppHint: Bool = false

    // Action Button Quick Dictate
    @Published var quickDictate: YapQuickDictateState? = nil

    // Keyboard Sandbox
    @Published var sandboxLastResult: String? = nil

    let store: YapSharedStore
    let formatter = YapTextFormatter()
    let recapEngine = YapQuickRecapEngine()
    let speechService = YapSpeechService()
    let sync: YapSyncManager

    private struct DictationContext {
        var source: YapDictationSource
        var requestId: UUID?
        var trigger: YapDictationTrigger
        var startedAt: Date
        var isSandbox: Bool
        var onSandboxResult: ((String) -> Void)?
    }

    private var context: DictationContext?
    private var ambientDemoTask: Task<Void, Never>?
    private var bridgeTimer: Timer?
    private var observerTokens: [(UUID, YapDarwinNotification)] = []
    private var lastSessionWrite = Date.distantPast
    private var speechObservation: AnyCancellable?

    init(store: YapSharedStore = .shared) {
        self.store = store
        self.sync = YapSyncManager(store: store)
        let loadedSettings = store.loadSettings()
        let loadedTurns = store.loadTurns()
        self.settings = loadedSettings
        self.history = store.loadHistory()
        self.turns = loadedTurns
        self.meetings = store.loadMeetings()
        self.selectedCatchUpWindow = loadedSettings.defaultCatchUpWindow
        self.catchUpSummary = recapEngine.summarize(
            turns: loadedTurns,
            window: loadedSettings.defaultCatchUpWindow,
            privacyLockEnabled: loadedSettings.privacyLockEnabled
        )

        // A fresh launch is never a warm bridge, whatever an earlier process left behind.
        store.clearBridgeStatus()
        store.clearPendingKeyboardCommand()
        var session = store.loadKeyboardSession()
        if session.status == .listening || session.status == .connecting || session.status == .processing {
            session.status = .idle
            session.partialText = ""
            store.saveKeyboardSession(session)
        }
        self.keyboardSession = session

        // Views read engine and model status through this object, so republish its changes.
        speechObservation = speechService.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }
        speechService.onEngineLost = { [weak self] in
            self?.bridgeDidCool()
        }
        sync.isAutoSyncEnabled = { [weak self] in
            self?.settings.autoSyncEnabled ?? true
        }
        sync.extraHost = { [weak self] in
            guard let self, !self.settings.macCompanionHost.isEmpty else { return "" }
            return "\(self.settings.macCompanionHost):\(self.settings.macCompanionPort)"
        }
        sync.onDataMerged = { [weak self] in
            self?.reloadFromStore()
        }
        setupDarwinObservers()
    }

    deinit {
        for (token, name) in observerTokens {
            YapDarwinNotifier.shared.removeObserver(token, for: name)
        }
    }

    // MARK: - App Lifecycle

    func sceneDidBecomeActive() {
        reloadFromStore()
        // Bring the microphone engine back if iOS took it while Yap was in the background.
        if let until = bridgeWarmUntil, Date() < until, !speechService.isEngineHot {
            if speechService.reviveEngineIfNeeded() {
                bridgeTick()
            }
        }
        sync.requestAutoSync(after: 0.4)
    }

    func reloadFromStore() {
        let loaded = store.loadSettings()
        if loaded != settings {
            settings = loaded
        }
        turns = store.loadTurns()
        history = store.loadHistory()
        refreshCatchUp()
    }

    // MARK: - Deep Links (`yap://dictate`, `yap://catchup`, `yap://keyboard`, `yap://quick-dictate`)

    func handleIncomingURL(_ url: URL) {
        guard url.scheme?.lowercased() == "yap" else { return }
        let host = url.host?.lowercased() ?? ""
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? {
            query.first(where: { $0.name == name })?.value
        }

        switch host {
        case "dictate":
            selectedTab = .dictate
            if value("source") == "keyboard" {
                // Cold wake from Yap Keyboard: take the microphone now, keep it warm, and let
                // the user go straight back to the app they were typing in.
                let requestId = value("request").flatMap(UUID.init(uuidString:))
                showsReturnToAppHint = true
                startVoiceBridge()
                startDictation(source: .keyboard, requestId: requestId, trigger: .tap)
            } else {
                startDictation(source: .app)
            }
        case "quick-dictate":
            beginQuickDictate()
        case "catchup":
            if let minutes = value("window").flatMap(Int.init), let window = YapCatchUpWindow(rawValue: minutes) {
                setCatchUpWindow(window)
            }
            showCatchUp()
        case "keyboard":
            selectedTab = .keyboard
        default:
            break
        }
    }

    func showCatchUp(window: YapCatchUpWindow? = nil) {
        if let window {
            setCatchUpWindow(window)
        }
        selectedTab = .ambient
        refreshCatchUp()
        isShowingCatchUpSheet = true
    }

    // MARK: - Dictation

    func toggleDictation(source: YapDictationSource = .app) {
        if isDictating {
            stopDictation()
        } else {
            startDictation(source: source)
        }
    }

    func startDictation(
        source: YapDictationSource = .app,
        requestId: UUID? = nil,
        trigger: YapDictationTrigger = .tap,
        isSandbox: Bool = false,
        onSandboxResult: ((String) -> Void)? = nil
    ) {
        if isDictating {
            // The same keyboard request arriving twice (URL plus Darwin command) is one dictation.
            if let requestId, context?.requestId == requestId { return }
            speechService.cancelDictation()
            if let previous = context?.requestId {
                publishSession(status: .idle, requestId: previous)
            }
        }

        context = DictationContext(
            source: source,
            requestId: requestId,
            trigger: trigger,
            startedAt: Date(),
            isSandbox: isSandbox,
            onSandboxResult: onSandboxResult
        )
        isDictating = true
        activeDictationSource = source
        activeTrigger = trigger
        livePartialText = ""
        audioLevel = 0.2
        dictationStatusBanner = nil

        if requestId != nil {
            publishSession(status: .listening, requestId: requestId)
            extendVoiceBridge()
        }

        // The Action Button finishes on its own after a pause; an auto-listen that hears nothing
        // gives up quietly; a session started by waking Yap allows time to switch back.
        var autoStop: TimeInterval?
        var giveUp: TimeInterval?
        switch (source, trigger) {
        case (.actionButton, _):
            autoStop = 2.0
            giveUp = 8.0
        case (.keyboard, .autoListen):
            giveUp = 6.0
        case (.keyboard, .tap) where requestId != nil:
            giveUp = 45.0
        default:
            break
        }

        speechService.startDictation(
            preferredEngine: settings.speechEngine,
            autoStopAfterSilence: autoStop,
            giveUpIfSilentFor: giveUp,
            onPartial: { [weak self] partial, level in
                guard let self, self.isDictating else { return }
                let textChanged = !partial.isEmpty && partial != self.livePartialText
                if textChanged {
                    self.livePartialText = partial
                }
                self.audioLevel = level
                guard let requestId = self.context?.requestId else { return }
                // Level-only updates are throttled; new words go out immediately.
                let now = Date()
                if textChanged || now.timeIntervalSince(self.lastSessionWrite) >= 0.2 {
                    self.lastSessionWrite = now
                    self.publishSession(
                        status: .listening,
                        requestId: requestId,
                        partial: self.livePartialText,
                        level: level
                    )
                }
            },
            onComplete: { [weak self] rawText, usedEngine in
                self?.finishDictation(rawText: rawText, usedEngine: usedEngine)
            },
            onError: { [weak self] message in
                self?.failDictation(message)
            }
        )
    }

    func stopDictation() {
        guard isDictating else { return }
        if let requestId = context?.requestId {
            publishSession(status: .processing, requestId: requestId, partial: livePartialText)
        }
        if quickDictate == .listening {
            quickDictate = .formatting
        }
        speechService.stopDictation()
    }

    /// Stops listening and discards the audio.
    func cancelDictation() {
        guard isDictating else { return }
        speechService.cancelDictation()
        let requestId = context?.requestId
        context = nil
        showsReturnToAppHint = false
        isDictating = false
        audioLevel = 0
        livePartialText = ""
        if let requestId {
            publishSession(status: .idle, requestId: requestId)
        }
    }

    private func finishDictation(rawText: String, usedEngine: YapSpeechEngine) {
        guard let context else { return }
        self.context = nil
        showsReturnToAppHint = false
        isDictating = false
        audioLevel = 0
        livePartialText = ""

        let duration = max(0.4, Date().timeIntervalSince(context.startedAt))
        let formatted = formatter.format(
            rawText,
            config: settings.formatting,
            vocabulary: settings.activeVocabulary,
            snippets: settings.activeSnippets
        )

        guard !formatted.isEmpty else {
            if let requestId = context.requestId {
                publishSession(status: .idle, requestId: requestId)
            }
            if context.source == .actionButton {
                quickDictate = .nothingHeard
            }
            return
        }

        if !context.isSandbox {
            currentRawText = rawText
            currentFormattedText = formatted
        }

        let item = YapDictationItem(
            rawText: rawText,
            formattedText: formatted,
            durationSeconds: duration,
            engineUsed: usedEngine,
            source: context.source
        )
        store.appendDictation(item)
        history = store.loadHistory()

        if let requestId = context.requestId {
            keyboardSession = YapKeyboardSessionState(
                status: .completed,
                finalText: formatted,
                finalTextId: item.id,
                engineLabel: usedEngine.shortName,
                requestId: requestId
            )
            store.saveKeyboardSession(keyboardSession)
            extendVoiceBridge()
        }

        switch context.source {
        case .actionButton:
            UIPasteboard.general.string = formatted
            quickDictate = .copied(formatted)
        case .app where settings.autoCopyDictations:
            UIPasteboard.general.string = formatted
        default:
            break
        }

        if context.isSandbox {
            sandboxLastResult = formatted
            if settings.autoCopyDictations {
                UIPasteboard.general.string = formatted
            }
            context.onSandboxResult?(formatted)
        }

        YapHaptics.success()
        sync.requestAutoSync()
    }

    private func failDictation(_ message: String) {
        let failed = context
        context = nil
        showsReturnToAppHint = false
        isDictating = false
        audioLevel = 0
        livePartialText = ""
        dictationStatusBanner = message
        if let requestId = failed?.requestId {
            publishSession(status: .error, requestId: requestId, error: message)
        }
        if failed?.source == .actionButton {
            quickDictate = .failed(message)
        }
    }

    private func publishSession(
        status: YapKeyboardSessionStatus,
        requestId: UUID?,
        partial: String = "",
        level: Double = 0,
        error: String? = nil
    ) {
        keyboardSession = YapKeyboardSessionState(
            status: status,
            partialText: partial,
            audioLevel: level,
            errorMessage: error,
            engineLabel: settings.speechEngine.shortName,
            requestId: requestId
        )
        store.saveKeyboardSession(keyboardSession)
    }

    func clearCurrentOutput() {
        currentRawText = ""
        currentFormattedText = ""
        livePartialText = ""
    }

    func deleteHistoryItem(_ item: YapDictationItem) {
        store.deleteDictation(id: item.id)
        history = store.loadHistory()
    }

    func copyToClipboard(_ text: String) {
        UIPasteboard.general.string = text
        YapHaptics.light()
    }

    // MARK: - Action Button: Dictate & Copy

    /// Called by `YapQuickDictateIntent`. Pressing the Action Button again while listening finishes.
    func beginQuickDictate() {
        if quickDictate == .listening, isDictating, context?.source == .actionButton {
            stopDictation()
            return
        }
        quickDictate = .listening
        YapHaptics.medium()
        startDictation(source: .actionButton)
    }

    func finishQuickDictate() {
        guard quickDictate == .listening else { return }
        stopDictation()
    }

    func dismissQuickDictate() {
        if isDictating, context?.source == .actionButton {
            cancelDictation()
        }
        quickDictate = nil
    }

    // MARK: - Keyboard Sandbox

    /// The in-app sandbox drives the same dictation pipeline directly, with no app switch.
    var sandboxPhase: YapKeyboardVoicePhase {
        guard isDictating, context?.isSandbox == true else { return .ready }
        return .listening(hold: activeTrigger == .hold)
    }

    func sandboxStart(trigger: YapDictationTrigger, onResult: @escaping (String) -> Void) {
        startDictation(source: .keyboard, trigger: trigger, isSandbox: true, onSandboxResult: onResult)
    }

    // MARK: - Warm Voice Bridge

    var isVoiceBridgeWarm: Bool {
        guard let bridgeWarmUntil else { return false }
        return speechService.isEngineHot && Date() < bridgeWarmUntil
    }

    private var keepWarmInterval: TimeInterval {
        TimeInterval(max(1, settings.bridgeKeepWarmMinutes) * 60)
    }

    /// Opens the microphone engine and starts stamping the heartbeat the keyboard looks for.
    /// Has to begin while Yap is in the foreground; from then on it survives in the background.
    func startVoiceBridge() {
        bridgeWarmUntil = Date().addingTimeInterval(keepWarmInterval)
        Task { @MainActor in
            let started = await self.speechService.beginKeepingWarm()
            guard started else {
                self.bridgeWarmUntil = nil
                self.store.clearBridgeStatus()
                self.dictationStatusBanner = "Yap needs microphone access to dictate from the keyboard."
                return
            }
            self.bridgeTick()
            self.scheduleBridgeHeartbeat()
        }
    }

    private func scheduleBridgeHeartbeat() {
        bridgeTimer?.invalidate()
        bridgeTimer = Timer.scheduledTimer(
            withTimeInterval: YapBridgeTiming.heartbeatInterval,
            repeats: true
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.bridgeTick()
            }
        }
    }

    func stopVoiceBridge() {
        bridgeTimer?.invalidate()
        bridgeTimer = nil
        bridgeWarmUntil = nil
        showsReturnToAppHint = false
        speechService.stopKeepingWarm()
        store.clearBridgeStatus()
    }

    /// Each keyboard dictation pushes the end of the keep-warm window out again.
    private func extendVoiceBridge() {
        guard bridgeWarmUntil != nil else { return }
        bridgeWarmUntil = Date().addingTimeInterval(keepWarmInterval)
    }

    private func bridgeTick() {
        guard let until = bridgeWarmUntil else { return }
        let now = Date()
        if now >= until, !isDictating {
            stopVoiceBridge()
            return
        }
        guard speechService.isEngineHot else {
            // The engine is gone; say so, so the keyboard offers a wake instead of waiting.
            store.clearBridgeStatus()
            return
        }
        store.writeBridgeHeartbeat(
            now: now,
            warmUntil: max(until, now.addingTimeInterval(YapBridgeTiming.heartbeatFreshness)),
            isCapturing: isDictating
        )
    }

    private func bridgeDidCool() {
        store.clearBridgeStatus()
    }

    // MARK: - Ambient & Meetings

    func toggleAmbientListening() {
        isAmbientListening.toggle()
        settings.ambientListeningEnabled = isAmbientListening
        saveSettings()

        if isAmbientListening {
            speechService.configureAudioSessionForDictation()
            startSimulatorAmbientFeedIfNeeded()
        } else {
            ambientDemoTask?.cancel()
            ambientDemoTask = nil
            if activeMeeting == nil {
                speechService.deactivateAudioSession()
            }
        }
    }

    func toggleMeetingRecording() {
        if var meeting = activeMeeting {
            meeting.isActive = false
            meeting.endedAt = Date()
            if let idx = meetings.firstIndex(where: { $0.id == meeting.id }) {
                meetings[idx] = meeting
            } else {
                meetings.insert(meeting, at: 0)
            }
            activeMeeting = nil
            store.saveMeetings(meetings)
            ambientDemoTask?.cancel()
            ambientDemoTask = nil
            if !isAmbientListening {
                speechService.deactivateAudioSession()
            }
            sync.requestAutoSync()
        } else {
            let formatter = DateFormatter()
            formatter.timeStyle = .short
            let meeting = YapMeetingSession(
                title: "Meeting · \(formatter.string(from: Date()))",
                startedAt: Date(),
                isActive: true,
                participants: ["You", "Maya", "Alex"]
            )
            activeMeeting = meeting
            meetings.insert(meeting, at: 0)
            store.saveMeetings(meetings)
            speechService.configureAudioSessionForDictation()
            startSimulatorAmbientFeedIfNeeded()
        }
    }

    func seedSampleConversation() {
        let sample = YapSharedStore.makeSampleConversation(now: Date())
        store.saveTurns(sample)
        turns = store.loadTurns()
        recapEngine.clearCache()
        refreshCatchUp()
        YapHaptics.success()
    }

    func appendQuickAmbientNote(speaker: String, text: String, tags: [YapSoundTag] = [.focus]) {
        let formatted = formatter.format(
            text,
            config: settings.formatting,
            vocabulary: settings.activeVocabulary,
            snippets: settings.activeSnippets
        )
        guard !formatted.isEmpty else { return }
        let turn = YapTranscriptTurn(
            speaker: speaker,
            text: formatted,
            timestamp: Date(),
            source: activeMeeting != nil ? .meeting : .ambient,
            sessionId: activeMeeting?.id,
            soundTags: tags,
            moodTag: .focused
        )
        store.appendTurn(turn)
        turns = store.loadTurns()
        refreshCatchUp()
        sync.requestAutoSync(after: 6)
    }

    func clearAmbientTurns() {
        store.clearTurns()
        turns = []
        recapEngine.clearCache()
        refreshCatchUp()
    }

    private func startSimulatorAmbientFeedIfNeeded() {
        guard speechService.isRunningOnSimulator else { return }
        ambientDemoTask?.cancel()
        ambientDemoTask = Task { @MainActor [weak self] in
            let demoLines: [(String, String, [YapSoundTag])] = [
                ("Maya", "Quick check-in: we're keeping all transcription strictly on-device with zero cloud uploads.", [.decision]),
                ("Alex", "The keyboard Quick Catch-Up tray pulls the latest 5, 10, and 15 minute summary directly from App Group storage.", [.focus]),
                ("You", "Let's test inserting the Catch-Up bullets straight into a message from the Keyboard tab.", [.actionItem])
            ]
            for (speaker, line, tags) in demoLines {
                try? await Task.sleep(for: .seconds(4))
                if Task.isCancelled { return }
                guard let self, self.isAmbientListening || self.activeMeeting != nil else { return }
                self.appendQuickAmbientNote(speaker: speaker, text: line, tags: tags)
            }
        }
    }

    // MARK: - Quick Catch-Up (5m / 10m / 15m)

    func setCatchUpWindow(_ window: YapCatchUpWindow) {
        selectedCatchUpWindow = window
        refreshCatchUp()
    }

    func refreshCatchUp() {
        // Immediate deterministic update for snappy UI.
        catchUpSummary = recapEngine.summarize(
            turns: turns,
            window: selectedCatchUpWindow,
            privacyLockEnabled: settings.privacyLockEnabled
        )

        // Opportunistic async upgrade via on-device FoundationModels when supported.
        let snapshotTurns = turns
        let snapshotWindow = selectedCatchUpWindow
        let locked = settings.privacyLockEnabled
        Task {
            let upgraded = await recapEngine.summarizeAsync(
                turns: snapshotTurns,
                window: snapshotWindow,
                privacyLockEnabled: locked
            )
            await MainActor.run {
                if self.selectedCatchUpWindow == snapshotWindow && self.settings.privacyLockEnabled == locked {
                    self.catchUpSummary = upgraded
                }
            }
        }
    }

    func toggleReadAloudCatchUp() {
        speechService.toggleReadAloud(text: catchUpSummary.shareableText)
    }

    // MARK: - Settings, Vocabulary & Snippets

    func saveSettings() {
        store.saveSettings(settings)
        refreshCatchUp()
    }

    func setDefaultCatchUpWindow(_ window: YapCatchUpWindow) {
        settings.defaultCatchUpWindow = window
        selectedCatchUpWindow = window
        saveSettings()
    }

    func setKeepWarmMinutes(_ minutes: Int) {
        settings.bridgeKeepWarmMinutes = minutes
        saveSettings()
        extendVoiceBridge()
    }

    func addVocabulary(spoken: String, replacement: String) {
        let s = spoken.trimmingCharacters(in: .whitespacesAndNewlines)
        let r = replacement.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty, !r.isEmpty else { return }
        settings.vocabulary.insert(YapVocabularyEntry(spokenForm: s, replacement: r), at: 0)
        saveSettings()
        sync.requestAutoSync()
    }

    /// Deleting leaves a tombstone so the removal reaches the Mac instead of being undone by it.
    func removeVocabulary(id: UUID) {
        guard let index = settings.vocabulary.firstIndex(where: { $0.id == id }) else { return }
        settings.vocabulary[index].isDeleted = true
        settings.vocabulary[index].updatedAt = YapSyncClock.now()
        saveSettings()
        sync.requestAutoSync()
    }

    func addSnippet(label: String, trigger: String, expansion: String) {
        let l = label.trimmingCharacters(in: .whitespacesAndNewlines)
        let t = trigger.trimmingCharacters(in: .whitespacesAndNewlines)
        let e = expansion.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !l.isEmpty, !t.isEmpty, !e.isEmpty else { return }
        settings.snippets.insert(YapSnippet(label: l, trigger: t, expansion: e), at: 0)
        saveSettings()
        sync.requestAutoSync()
    }

    func removeSnippet(id: UUID) {
        guard let index = settings.snippets.firstIndex(where: { $0.id == id }) else { return }
        settings.snippets[index].isDeleted = true
        settings.snippets[index].updatedAt = YapSyncClock.now()
        saveSettings()
        sync.requestAutoSync()
    }

    // MARK: - Darwin Cross-Process Bridge

    private func observe(_ name: YapDarwinNotification, _ handler: @escaping @MainActor (YapAppModel) -> Void) {
        let token = YapDarwinNotifier.shared.observe(name) { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                handler(self)
            }
        }
        observerTokens.append((token, name))
    }

    private func setupDarwinObservers() {
        observe(.commandPosted) { $0.processPendingKeyboardCommand() }
        observe(.storeUpdated) { model in
            model.turns = model.store.loadTurns()
            model.history = model.store.loadHistory()
        }
    }

    private func processPendingKeyboardCommand() {
        guard let command = store.consumePendingKeyboardCommand() else { return }
        switch command.action {
        case .startDictation:
            // A command that sat unread while Yap was suspended must not start the mic later.
            guard !YapBridgeLogic.isStale(command) else { return }
            startDictation(
                source: .keyboard,
                requestId: command.requestId ?? UUID(),
                trigger: command.trigger ?? .tap
            )
        case .stopDictation:
            if isDictating, command.requestId == nil || command.requestId == context?.requestId {
                stopDictation()
            } else if let requestId = command.requestId {
                // Nothing to finish (a hold released before listening began): tell the keyboard.
                publishSession(status: .idle, requestId: requestId)
            }
        case .cancelDictation:
            if isDictating, command.requestId == nil || command.requestId == context?.requestId {
                cancelDictation()
            }
        case .triggerCatchUp:
            if let minutes = command.windowMinutes, let window = YapCatchUpWindow(rawValue: minutes) {
                setCatchUpWindow(window)
            } else {
                refreshCatchUp()
            }
        case .insertText, .heartbeat:
            break
        }
    }
}
