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

/// Central app state & background Keyboard IPC bridge (`yap://dictate` + Darwin notifications).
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

    // Ambient & Meeting State
    @Published var isAmbientListening: Bool = false
    @Published var activeMeeting: YapMeetingSession? = nil

    // Quick Catch-Up State
    @Published var selectedCatchUpWindow: YapCatchUpWindow = .tenMinutes
    @Published var catchUpSummary: YapCatchUpSummary

    // Keyboard Bridge State
    @Published var keyboardSession: YapKeyboardSessionState = YapKeyboardSessionState()

    let store: YapSharedStore
    let formatter = YapTextFormatter()
    let recapEngine = YapQuickRecapEngine()
    let speechService = YapSpeechService()

    private var dictationStartedAt: Date?
    private var activeDictationSource: YapDictationSource = .app
    private var onSandboxDictationResult: ((String) -> Void)?
    private var ambientDemoTask: Task<Void, Never>?
    private var commandObserverToken: UUID?
    private var storeObserverToken: UUID?

    init(store: YapSharedStore = .shared) {
        self.store = store
        let loadedSettings = store.loadSettings()
        let loadedTurns = store.loadTurns()
        self.settings = loadedSettings
        self.history = store.loadHistory()
        self.turns = loadedTurns
        self.meetings = store.loadMeetings()
        self.selectedCatchUpWindow = loadedSettings.defaultCatchUpWindow
        self.keyboardSession = store.loadKeyboardSession()
        self.catchUpSummary = recapEngine.summarize(
            turns: loadedTurns,
            window: loadedSettings.defaultCatchUpWindow,
            privacyLockEnabled: loadedSettings.privacyLockEnabled
        )

        setupDarwinObservers()
    }

    deinit {
        if let token = commandObserverToken {
            YapDarwinNotifier.shared.removeObserver(token, for: .commandPosted)
        }
        if let token = storeObserverToken {
            YapDarwinNotifier.shared.removeObserver(token, for: .storeUpdated)
        }
    }

    // MARK: - Deep Link Routing (`yap://dictate`, `yap://catchup`, `yap://keyboard`)

    func handleIncomingURL(_ url: URL) {
        guard url.scheme?.lowercased() == "yap" else { return }
        let host = url.host?.lowercased() ?? ""

        switch host {
        case "dictate":
            selectedTab = .dictate
            dictationStatusBanner = "Keyboard Voice Bridge active — return to your app anytime."
            startDictation(source: .keyboard)
        case "catchup":
            selectedTab = .ambient
            if let comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
               let windowStr = comps.queryItems?.first(where: { $0.name == "window" })?.value,
               let minutes = Int(windowStr),
               let window = YapCatchUpWindow(rawValue: minutes) {
                setCatchUpWindow(window)
            }
            refreshCatchUp()
        case "keyboard":
            selectedTab = .keyboard
        default:
            break
        }
    }

    // MARK: - Dictation Actions

    func toggleDictation(source: YapDictationSource = .app, sandboxCallback: ((String) -> Void)? = nil) {
        if isDictating {
            stopDictation()
        } else {
            startDictation(source: source, sandboxCallback: sandboxCallback)
        }
    }

    func startDictation(source: YapDictationSource = .app, sandboxCallback: ((String) -> Void)? = nil) {
        guard !isDictating else { return }
        isDictating = true
        activeDictationSource = source
        onSandboxDictationResult = sandboxCallback
        dictationStartedAt = Date()
        livePartialText = ""
        audioLevel = 0.25

        let engineLabel = settings.speechEngine.shortName
        keyboardSession = YapKeyboardSessionState(
            status: .listening,
            partialText: "",
            finalText: nil,
            finalTextId: nil,
            audioLevel: 0.25,
            errorMessage: nil,
            engineLabel: engineLabel
        )
        store.saveKeyboardSession(keyboardSession)

        speechService.startDictation(
            preferredEngine: settings.speechEngine,
            onPartial: { [weak self] partial, level in
                guard let self, self.isDictating else { return }
                if !partial.isEmpty {
                    self.livePartialText = partial
                }
                self.audioLevel = level
                self.keyboardSession.status = .listening
                self.keyboardSession.partialText = self.livePartialText
                self.keyboardSession.audioLevel = level
                self.store.saveKeyboardSession(self.keyboardSession)
            },
            onComplete: { [weak self] rawText, usedEngine in
                self?.finishDictation(rawText: rawText, usedEngine: usedEngine)
            },
            onError: { [weak self] message in
                guard let self else { return }
                self.isDictating = false
                self.audioLevel = 0
                self.dictationStatusBanner = message
                self.keyboardSession.status = .error
                self.keyboardSession.errorMessage = message
                self.store.saveKeyboardSession(self.keyboardSession)
            }
        )
    }

    func stopDictation() {
        guard isDictating else { return }
        speechService.stopDictation(preferredEngine: settings.speechEngine) { [weak self] rawText, usedEngine in
            self?.finishDictation(rawText: rawText, usedEngine: usedEngine)
        }
    }

    private func finishDictation(rawText: String, usedEngine: YapSpeechEngine) {
        guard isDictating || !rawText.isEmpty else { return }
        isDictating = false
        audioLevel = 0

        let duration = max(0.4, Date().timeIntervalSince(dictationStartedAt ?? Date()))
        let formatted = formatter.format(
            rawText,
            config: settings.formatting,
            vocabulary: settings.vocabulary,
            snippets: settings.snippets
        )

        guard !formatted.isEmpty else {
            keyboardSession.status = .idle
            keyboardSession.partialText = ""
            store.saveKeyboardSession(keyboardSession)
            return
        }

        currentRawText = rawText
        currentFormattedText = formatted
        livePartialText = ""

        let item = YapDictationItem(
            rawText: rawText,
            formattedText: formatted,
            durationSeconds: duration,
            engineUsed: usedEngine,
            source: activeDictationSource
        )
        store.appendDictation(item)
        history = store.loadHistory()

        keyboardSession = YapKeyboardSessionState(
            status: .completed,
            partialText: "",
            finalText: formatted,
            finalTextId: item.id,
            audioLevel: 0,
            errorMessage: nil,
            engineLabel: usedEngine.shortName
        )
        store.saveKeyboardSession(keyboardSession)

        if let callback = onSandboxDictationResult {
            callback(formatted)
            onSandboxDictationResult = nil
        }
        YapHaptics.success()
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
        } else {
            let formatter = DateFormatter()
            formatter.timeStyle = .short
            let meeting = YapMeetingSession(
                title: "Sync · \(formatter.string(from: Date()))",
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
            vocabulary: settings.vocabulary,
            snippets: settings.snippets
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
        keyboardSession.engineLabel = settings.speechEngine.shortName
        store.saveKeyboardSession(keyboardSession)
        refreshCatchUp()
    }

    func setDefaultCatchUpWindow(_ window: YapCatchUpWindow) {
        settings.defaultCatchUpWindow = window
        selectedCatchUpWindow = window
        saveSettings()
    }

    func addVocabulary(spoken: String, replacement: String) {
        let s = spoken.trimmingCharacters(in: .whitespacesAndNewlines)
        let r = replacement.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty, !r.isEmpty else { return }
        settings.vocabulary.insert(YapVocabularyEntry(spokenForm: s, replacement: r), at: 0)
        saveSettings()
    }

    func removeVocabulary(id: UUID) {
        settings.vocabulary.removeAll { $0.id == id }
        saveSettings()
    }

    func addSnippet(label: String, trigger: String, expansion: String) {
        let l = label.trimmingCharacters(in: .whitespacesAndNewlines)
        let t = trigger.trimmingCharacters(in: .whitespacesAndNewlines)
        let e = expansion.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !l.isEmpty, !t.isEmpty, !e.isEmpty else { return }
        settings.snippets.insert(YapSnippet(label: l, trigger: t, expansion: e), at: 0)
        saveSettings()
    }

    func removeSnippet(id: UUID) {
        settings.snippets.removeAll { $0.id == id }
        saveSettings()
    }

    // MARK: - Darwin Cross-Process Bridge

    private func setupDarwinObservers() {
        commandObserverToken = YapDarwinNotifier.shared.observe(.commandPosted) { [weak self] in
            Task { @MainActor [weak self] in
                self?.processPendingKeyboardCommand()
            }
        }

        storeObserverToken = YapDarwinNotifier.shared.observe(.storeUpdated) { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.turns = self.store.loadTurns()
                self.history = self.store.loadHistory()
            }
        }
    }

    private func processPendingKeyboardCommand() {
        guard let cmd = store.consumePendingKeyboardCommand() else { return }
        switch cmd.action {
        case .startDictation:
            startDictation(source: .keyboard)
        case .stopDictation:
            stopDictation()
        case .triggerCatchUp:
            if let minutes = cmd.windowMinutes, let window = YapCatchUpWindow(rawValue: minutes) {
                setCatchUpWindow(window)
            } else {
                refreshCatchUp()
            }
        case .insertText, .heartbeat:
            break
        }
    }
}
