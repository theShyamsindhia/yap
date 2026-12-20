import UIKit
import SwiftUI
import YapCore

/// State for the keyboard extension. Talks to the host app only through the App Group
/// store and Darwin notifications, and never waits on it without a deadline.
@MainActor
final class KeyboardExtensionViewModel: ObservableObject {
    @Published var phase: YapKeyboardVoicePhase = .needsWake
    @Published var liveText: String = ""
    @Published var audioLevel: Double = 0
    @Published var note: String?
    /// The dictation inserted last, for Copy and Insert Again.
    @Published var lastResult: String?
    /// A dictation was just inserted and the bar offers what can be done with it.
    @Published var showsResultActions: Bool = false
    /// A finished dictation that is waiting for Insert or Discard, because the cursor may
    /// no longer be where it was asked for.
    @Published private(set) var pendingText: String?
    @Published var settings: YapSettings
    /// Settings → Keyboard, as Yap last saved it. Read from the shared store when the
    /// keyboard is built, when it appears, as the field changes, and the moment Yap says a
    /// switch was flipped (`keyboardPreferencesChanged`).
    @Published private(set) var keyboardPreferences: YapKeyboardPreferences
    @Published var turns: [YapTranscriptTurn]
    @Published var hasFullAccess: Bool = false
    @Published var needsInputModeSwitchKey: Bool = true
    @Published var canUndo: Bool = false
    /// The dictation in the field went in by itself: Undo leads the bar.
    @Published private(set) var offersUndoFirst: Bool = false
    @Published var isCompact: Bool = false

    /// Inserts text at the cursor and returns whether the keyboard is on screen to receive it.
    var insertText: ((String) -> Bool)?
    /// Which document the cursor is in right now, and the text in front of it.
    var currentAnchor: (() -> YapDocumentAnchor)?
    /// The text in front of the cursor, as the app hands it to the keyboard.
    var contextBeforeInput: (() -> String?)?
    /// The keyboard preferences are not what they were: the typing session takes them.
    /// Handed the ones that were in effect before.
    var onKeyboardPreferencesChanged: ((_ previous: YapKeyboardPreferences) -> Void)?
    /// Opens the host app. The completion reports whether iOS accepted the request.
    var openHostApp: ((URL, @escaping (Bool) -> Void) -> Void)?
    var openSystemSettings: (() -> Void)?

    private let store: YapSharedStore
    private var activeRequest: YapKeyboardPendingRequest?
    private var lastHandledFinalId: UUID?
    private var undo = YapKeyboardUndoStack()
    private var undoCheck: Task<Void, Never>?
    private var lastOwnEditAt = Date.distantPast
    private var watchdog: Task<Void, Never>?
    private var noteTask: Task<Void, Never>?
    private var warmthTimer: Timer?
    private var observerTokens: [(UUID, YapDarwinNotification)] = []
    private var keyboardPreferencesLoadedAt = Date.distantPast
    private(set) var isVisible = false
    /// The keyboard has finished appearing, so the text field it types into is known.
    private var isOnScreen = false
    private var lastDeliveryAt = Date.distantPast
    private var presenceTimer: Timer?
    /// The field the presence stamp last named.
    private var presenceDocumentID: String?
    /// The last Action Button dictation this keyboard dealt with.
    private var lastHandledDeliveryId: UUID?

    /// A request older than this is abandoned rather than resumed.
    private static let requestLifetime: TimeInterval = 10 * 60

    init(store: YapSharedStore = .shared) {
        self.store = store
        self.settings = store.loadSettings()
        self.keyboardPreferences = store.loadKeyboardPreferences()
        self.turns = store.loadTurns()
        observeBridge()
    }

    deinit {
        for (token, name) in observerTokens {
            YapDarwinNotifier.shared.removeObserver(token, for: name)
        }
    }

    // MARK: - Lifecycle

    func keyboardWillAppear() {
        isVisible = true
        settings = store.loadSettings()
        reloadKeyboardPreferences()
        turns = store.loadTurns()
        // Tells Yap that the keyboard is set up. Only reaches it with Full Access.
        store.saveKeyboardSetupStatus(YapKeyboardSetupStatus(hasFullAccess: hasFullAccess))
        log("appear", ["full_access": hasFullAccess, "warm": store.isBridgeWarm()])
        if activeRequest == nil,
           let saved = store.loadPendingKeyboardRequest(),
           Date().timeIntervalSince1970 - saved.startedAt < Self.requestLifetime {
            // The keyboard process was recreated while Yap was in front: pick the session back up.
            activeRequest = saved
        }
        refreshSession()
        warmthTimer?.invalidate()
        warmthTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshIdlePhase()
            }
        }
    }

    /// The keyboard is fully on screen and its text field is known: a dictation that
    /// finished while it was away can be placed now.
    func keyboardDidAppear() {
        isOnScreen = true
        countWakeReturn()
        refreshSession()
        beginPresence()
        // One that was posted while the keyboard was still coming up.
        handleDirectDelivery()
    }

    func keyboardDidDisappear() {
        isVisible = false
        isOnScreen = false
        warmthTimer?.invalidate()
        warmthTimer = nil
        endPresence()
        // The next field starts clean: nothing to undo there, and no result to act on.
        undoCheck?.cancel()
        undo.removeAll()
        canUndo = false
        offersUndoFirst = false
        showsResultActions = false
        log("disappear", ["busy": phase.isBusy])
    }

    /// A dictation started by waking Yap counts how often the keyboard has appeared since:
    /// only the first time back is taken to be the field the user left.
    private func countWakeReturn() {
        guard var request = activeRequest, var wake = request.wake else { return }
        wake.appearances += 1
        request.wake = wake
        activeRequest = request
        store.savePendingKeyboardRequest(request)
    }

    // MARK: - Presence (Action Button Straight Into This Keyboard)

    /// Says "there is a cursor here" for as long as the keyboard is on screen, so an
    /// Action Button dictation can be typed into the app in front. Needs Full Access, like
    /// everything that reaches Yap.
    private func beginPresence() {
        guard hasFullAccess else { return }
        stampPresence()
        presenceTimer?.invalidate()
        presenceTimer = Timer.scheduledTimer(
            withTimeInterval: YapActiveKeyboardPresence.heartbeatInterval,
            repeats: true
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.stampPresence()
            }
        }
    }

    private func stampPresence() {
        guard hasFullAccess, isVisible, isOnScreen else { return }
        let anchor = currentAnchor?()
        presenceDocumentID = anchor?.documentID
        store.saveActiveKeyboardPresence(YapActiveKeyboardPresence(isVisible: true, anchor: anchor))
    }

    private func endPresence() {
        presenceTimer?.invalidate()
        presenceTimer = nil
        presenceDocumentID = nil
        guard hasFullAccess else { return }
        store.saveActiveKeyboardPresence(YapActiveKeyboardPresence(isVisible: false))
    }

    /// Yap has an Action Button dictation for the keyboard on screen. It is typed at the
    /// cursor when this is the field Yap saw the keyboard in; if the cursor has moved to
    /// another field since, it waits behind Insert and Discard instead. Either way Yap is
    /// told, so it does not send the same text to the Mac as well.
    func handleDirectDelivery() {
        guard hasFullAccess, let delivery = store.loadKeyboardDelivery() else { return }
        let current = currentAnchor?() ?? YapDocumentAnchor(documentID: nil, contextBeforeInput: nil)
        let acceptance = YapKeyboardDirectInsert.accept(
            delivery,
            current: current,
            isOnScreen: isVisible && isOnScreen,
            handled: lastHandledDeliveryId
        )
        // Left where it is when it is not for this keyboard: Yap withdraws it.
        guard acceptance != .ignore, store.consumeKeyboardDelivery()?.id == delivery.id else { return }
        lastHandledDeliveryId = delivery.id

        switch acceptance {
        case .insert:
            // Anything still waiting behind Insert and Discard makes way; it stays in
            // Yap's history.
            pendingText = nil
            deliver(delivery.text, offersUndo: true, copies: false)
            store.saveKeyboardDeliveryAck(YapKeyboardDeliveryAck(
                id: delivery.id,
                outcome: showsResultActions ? .inserted : .ignored
            ))
            log("direct.insert", ["chars": delivery.text.count, "inserted": showsResultActions])
        case .askFirst:
            pendingText = delivery.text
            showsResultActions = false
            store.saveKeyboardDeliveryAck(YapKeyboardDeliveryAck(id: delivery.id, outcome: .pending))
            log("direct.ask", ["chars": delivery.text.count])
        case .ignore:
            break
        }
    }

    /// Reads Settings → Keyboard again and, when anything in it changed, hands it on.
    ///
    /// - Parameter minimumInterval: skip the read when the last one was more recent than
    ///   this. `textDidChange` passes one: it fires for every key, and the Darwin
    ///   notification is what carries a change that is made while the keyboard is up.
    func reloadKeyboardPreferences(minimumInterval: TimeInterval = 0) {
        let now = Date()
        guard now.timeIntervalSince(keyboardPreferencesLoadedAt) >= minimumInterval else { return }
        keyboardPreferencesLoadedAt = now
        let loaded = store.loadKeyboardPreferences()
        guard loaded != keyboardPreferences else { return }
        let previous = keyboardPreferences
        keyboardPreferences = loaded
        log("preferences_changed", ["generation": loaded.dictionaryResetGeneration])
        onKeyboardPreferencesChanged?(previous)
    }

    /// Called ~220 ms after the keyboard appears. Starts listening only when the bridge is
    /// already warm; a cold bridge is never woken without a tap, so nothing steals focus.
    ///
    /// - Parameter isQwerty: the letter keys are showing: someone who is typing gets to type.
    func autoListenIfReady(isQwerty: Bool) {
        guard isVisible else { return }
        // Text that was just inserted on the way back from Yap should not start another take.
        guard Date().timeIntervalSince(lastDeliveryAt) > 2 else { return }
        // Nor should a dictation that is waiting to be placed be pushed aside.
        guard pendingText == nil else { return }
        let status = store.loadBridgeStatus()
        guard YapBridgeLogic.shouldAutoListen(
            hasFullAccess: hasFullAccess,
            // "Auto-Listen on Keyboard Open". Saving it writes the older setting in
            // `YapSettings` too, and reading it falls back there, so the two agree.
            autoListenEnabled: keyboardPreferences.autoListenOnKeyboardOpen,
            isWarm: YapBridgeLogic.isWarm(status),
            isBusy: phase.isBusy || activeRequest != nil,
            isQwerty: isQwerty,
            hostIsCapturing: status?.isCapturing ?? false
        ) else { return }
        log("auto_listen")
        start(trigger: .autoListen)
    }

    // MARK: - Voice Key

    func voiceTapped() {
        switch phase {
        case .ready, .needsWake:
            start(trigger: .tap)
        case .listening:
            finish()
        case .connecting:
            cancel()
        case .processing:
            break
        case .needsFullAccess:
            openSystemSettings?()
        }
    }

    func voiceHoldBegan() {
        switch phase {
        case .ready:
            start(trigger: .hold)
        case .needsWake:
            // Waking Yap takes the user out of this app, so a hold becomes a hands-free session.
            start(trigger: .tap)
        case .listening:
            finish()
        case .needsFullAccess:
            openSystemSettings?()
        case .connecting, .processing:
            break
        }
    }

    func voiceHoldEnded() {
        guard let request = activeRequest, request.trigger == .hold else { return }
        switch phase {
        case .listening, .connecting:
            finish()
        default:
            break
        }
    }

    /// Cancel in the bar: stop listening and keep nothing.
    func voiceCancelled() {
        switch phase {
        case .connecting, .listening:
            cancel()
        default:
            break
        }
    }

    private func start(trigger: YapDictationTrigger) {
        let decision = YapBridgeLogic.decideStart(
            hasFullAccess: hasFullAccess,
            status: store.loadBridgeStatus()
        )
        log("start", ["trigger": trigger.rawValue, "decision": String(describing: decision)])
        switch decision {
        case .needsFullAccess:
            phase = .needsFullAccess
            openSystemSettings?()

        case .startWarm:
            let request = YapKeyboardPendingRequest(trigger: trigger, anchor: currentAnchor?())
            begin(request)
            store.postKeyboardCommand(YapKeyboardCommand(
                action: .startDictation,
                payload: "keyboard",
                requestId: request.id,
                trigger: trigger
            ))
            armWatchdog(after: YapBridgeTiming.wakeAckTimeout) { model in
                // Yap stopped answering even though its heartbeat looked fresh.
                model.log("start.timeout", ["request": request.id])
                model.store.clearPendingKeyboardCommand()
                model.abandonRequest()
                model.phase = .needsWake
                model.flash("Yap didn't answer")
            }

        case .wakeHost:
            guard trigger != .autoListen else { return }
            wakeHost()
        }
    }

    private func wakeHost() {
        // The trip to Yap and back starts here; see `YapPendingDeliveryLogic.isSoftVerified`.
        let request = YapKeyboardPendingRequest(trigger: .tap, anchor: currentAnchor?(), wake: YapWakeReturn())
        begin(request)
        log("wake.requested", ["request": request.id])

        var components = URLComponents()
        components.scheme = "yap"
        components.host = "dictate"
        components.queryItems = [
            URLQueryItem(name: "source", value: "keyboard"),
            URLQueryItem(name: "request", value: request.id.uuidString)
        ]
        guard let url = components.url, let openHostApp else {
            failWake()
            return
        }

        openHostApp(url) { [weak self] opened in
            Task { @MainActor [weak self] in
                guard let self, !opened, self.activeRequest?.id == request.id else { return }
                self.failWake()
            }
        }
        armWatchdog(after: YapBridgeTiming.wakeAckTimeout) { model in
            model.failWake()
        }
    }

    private func failWake() {
        log("wake.failed", ["request": activeRequest?.id])
        watchdog?.cancel()
        abandonRequest()
        phase = .needsWake
        flash("Open Yap, then come back", duration: 4)
    }

    private func begin(_ request: YapKeyboardPendingRequest) {
        activeRequest = request
        store.savePendingKeyboardRequest(request)
        liveText = ""
        audioLevel = 0
        note = nil
        // A new dictation replaces one that was still waiting to be placed. Its text
        // stays in Yap's history.
        pendingText = nil
        showsResultActions = false
        offersUndoFirst = false
        phase = .connecting
    }

    private func finish() {
        guard var request = activeRequest else {
            refreshIdlePhase()
            return
        }
        // Finishing from the keyboard says where the text is wanted: here.
        request.anchor = currentAnchor?() ?? request.anchor
        activeRequest = request
        store.savePendingKeyboardRequest(request)
        let requestId = request.id
        log("finish", ["request": requestId])
        store.postKeyboardCommand(YapKeyboardCommand(
            action: .stopDictation,
            payload: "keyboard",
            requestId: requestId
        ))
        phase = .processing
        armWatchdog(after: YapBridgeTiming.finishTimeout) { model in
            model.log("finish.timeout", ["request": requestId])
            model.abandonRequest()
            model.refreshIdlePhase()
            model.flash("Yap didn't answer")
        }
    }

    private func cancel() {
        guard let request = activeRequest else {
            refreshIdlePhase()
            return
        }
        log("cancel", ["request": request.id])
        store.postKeyboardCommand(YapKeyboardCommand(
            action: .cancelDictation,
            payload: "keyboard",
            requestId: request.id
        ))
        watchdog?.cancel()
        abandonRequest()
        refreshIdlePhase()
    }

    private func abandonRequest() {
        activeRequest = nil
        store.clearPendingKeyboardRequest()
        liveText = ""
        audioLevel = 0
    }

    /// Runs `onTimeout` unless the phase has moved on. The store is re-read first, so a reply
    /// that arrived while the keyboard was suspended is never mistaken for a timeout.
    private func armWatchdog(after seconds: TimeInterval, onTimeout: @escaping (KeyboardExtensionViewModel) -> Void) {
        watchdog?.cancel()
        let expected = phase
        let requestId = activeRequest?.id
        let startedAt = Date()
        watchdog = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(Int(seconds * 1000)))
            guard !Task.isCancelled, let self else { return }
            self.refreshSession()
            guard self.phase == expected, self.activeRequest?.id == requestId else { return }
            // Text that is ready but waiting for the keyboard to come back is not a timeout.
            let session = self.store.loadKeyboardSession()
            if session.status == .completed, session.requestId == requestId, requestId != nil { return }
            guard YapBridgeLogic.hasTimedOut(
                requestedAt: startedAt,
                acknowledged: false,
                timeout: seconds
            ) else { return }
            onTimeout(self)
        }
    }

    // MARK: - Session Updates From The Host App

    func refreshSession() {
        guard let request = activeRequest else {
            refreshIdlePhase()
            return
        }
        let session = store.loadKeyboardSession()
        // Results of dictations started elsewhere (in Yap, or the Action Button) are not ours to insert.
        guard session.requestId == request.id else { return }

        switch session.status {
        case .connecting:
            break
        case .listening:
            // Level updates still in flight after we asked to finish must not undo that.
            guard phase != .processing else { return }
            if !phase.isListening {
                log("listening", [
                    "request": request.id,
                    "ack_ms": Int((Date().timeIntervalSince1970 - request.startedAt) * 1000)
                ])
            }
            phase = .listening(hold: request.trigger == .hold)
            liveText = session.partialText
            audioLevel = session.audioLevel
            watchdog?.cancel()
            watchdog = nil
        case .processing:
            if phase != .processing {
                phase = .processing
            }
        case .completed:
            // Wait until the keyboard is on screen and knows which field it is typing into.
            guard isVisible, isOnScreen else { return }
            watchdog?.cancel()
            let text = session.finalText ?? ""
            if !text.isEmpty, session.finalTextId != lastHandledFinalId {
                lastHandledFinalId = session.finalTextId
                place(text, for: request, completedAt: session.updatedAt)
            }
            abandonRequest()
            refreshIdlePhase()
        case .idle:
            watchdog?.cancel()
            log("nothing_heard", ["request": request.id, "trigger": request.trigger.rawValue])
            let quiet = request.trigger == .autoListen
            abandonRequest()
            refreshIdlePhase()
            if !quiet {
                flash(session.errorMessage ?? "Didn't catch that")
            }
        case .error:
            watchdog?.cancel()
            log("error", ["request": request.id])
            abandonRequest()
            refreshIdlePhase()
            flash(session.errorMessage ?? "Yap couldn't listen", duration: 4)
        }
    }

    /// With no dictation in flight, the voice key shows whether a tap dictates in place
    /// (bridge warm) or first has to open Yap (bridge cold).
    private func refreshIdlePhase() {
        guard activeRequest == nil else { return }
        let next: YapKeyboardVoicePhase
        if !hasFullAccess {
            next = .needsFullAccess
        } else if store.isBridgeWarm() {
            next = .ready
        } else {
            next = .needsWake
        }
        if phase != next {
            phase = next
        }
    }

    /// Puts a finished dictation where it belongs. It is only inserted by itself when the
    /// cursor is certainly where the dictation was asked for; otherwise the bar shows
    /// "Dictation ready" with Insert and Discard. A reply must never land in another chat.
    private func place(_ text: String, for request: YapKeyboardPendingRequest, completedAt: Date) {
        let decision: YapPendingDeliveryDecision
        if let currentAnchor {
            decision = YapPendingDeliveryLogic.decide(
                anchor: request.anchor,
                current: currentAnchor(),
                completedAt: completedAt,
                wake: request.wake
            )
        } else {
            decision = .askFirst(.unverifiable)
        }
        switch decision {
        case .insert:
            log("deliver", ["request": request.id, "decision": "insert", "chars": text.count])
            deliver(text)
        case .autoInsert:
            // Everything a keyboard can see says this is the field the user left to wake
            // Yap. It goes in, with Undo leading the bar in case it is not.
            log("deliver", ["request": request.id, "decision": "auto_insert", "chars": text.count])
            deliver(text, offersUndo: true)
        case .askFirst(let reason):
            log("deliver", ["request": request.id, "decision": "ask", "reason": reason.rawValue, "chars": text.count])
            pendingText = text
            showsResultActions = false
        }
    }

    /// - Parameters:
    ///   - offersUndo: the text was not asked for at this cursor a moment ago, so Undo
    ///     leads the bar for as long as it can still take it back out.
    ///   - copies: whether the keyboard may put it on the clipboard. Yap already has, for
    ///     a dictation that came from the Action Button.
    private func deliver(_ text: String, offersUndo: Bool = false, copies: Bool = true) {
        let inserted = insertText?(text + " ") ?? false
        lastResult = text
        lastDeliveryAt = Date()
        showsResultActions = inserted
        offersUndoFirst = inserted && offersUndo
        if copies, settings.autoCopyDictations, hasFullAccess {
            UIPasteboard.general.string = text
            flash(inserted ? "Inserted · Copied" : "Copied", duration: offersUndo ? 6 : 1.4)
        } else if inserted {
            flash("Inserted", duration: offersUndo ? 6 : 1.4)
        }
    }

    /// Insert on "Dictation ready".
    func insertPending() {
        guard let text = pendingText else { return }
        pendingText = nil
        log("pending.insert", ["chars": text.count])
        deliver(text)
    }

    /// Discard on "Dictation ready". The text is still in Yap's history.
    func discardPending() {
        guard pendingText != nil else { return }
        pendingText = nil
        log("pending.discard")
        flash("Discarded · Still in Yap")
    }

    // MARK: - Result Actions

    func copyLastResult() {
        guard let lastResult else { return }
        guard hasFullAccess else {
            flash("Copy needs Full Access")
            return
        }
        UIPasteboard.general.string = lastResult
        flash("Copied", duration: 1.4)
    }

    func insertLastResultAgain() {
        guard let lastResult else { return }
        if insertText?(lastResult + " ") ?? false {
            flash("Inserted", duration: 1.4)
        }
    }

    /// A key was typed: the result actions for the last dictation make way.
    func userTyped() {
        if showsResultActions {
            showsResultActions = false
        }
        if offersUndoFirst {
            offersUndoFirst = false
        }
    }

    // MARK: - Undo

    /// The keyboard inserted `text` at the cursor.
    func recordInsertion(_ text: String) {
        undo.record(text)
        canUndo = undo.canUndo
        ownEditHappened()
        // Check that the app took the text as it was given (a field with a length limit,
        // or one that rewrites what is typed, may not have).
        scheduleUndoCheck()
    }

    /// The keyboard changed the text itself (a key, Delete, Undo).
    func ownEditHappened() {
        lastOwnEditAt = Date()
    }

    /// How many backward deletes take the last insertion back out, or `nil` when the text
    /// in front of the cursor is no longer exactly what the keyboard put there.
    func popUndo() -> Int? {
        let count = undo.popForUndo(contextBeforeInput: contextBeforeInput?())
        canUndo = undo.canUndo
        if offersUndoFirst {
            // Used, or no longer possible: either way the bar goes back to normal.
            offersUndoFirst = false
            showsResultActions = false
            note = count == nil ? note : nil
        }
        log("undo", ["chars": count, "refused": count == nil])
        return count
    }

    /// Called whenever the text or the selection changes. The cursor moving, an edit, or a
    /// different field make Undo unsafe: it is switched off before it can be pressed.
    func documentChanged() {
        scheduleUndoCheck()
        // A different field: say so at once, so an Action Button dictation is not aimed
        // at the one the cursor just left.
        if isOnScreen, presenceTimer != nil, currentAnchor?().documentID != presenceDocumentID {
            stampPresence()
        }
    }

    private func scheduleUndoCheck() {
        guard undo.canUndo else { return }
        undoCheck?.cancel()
        // Right after the keyboard's own insertion some apps still report the old text.
        let wait = max(0, 0.35 - Date().timeIntervalSince(lastOwnEditAt))
        undoCheck = Task { @MainActor [weak self] in
            if wait > 0 {
                try? await Task.sleep(for: .milliseconds(Int(wait * 1000)))
            }
            guard !Task.isCancelled, let self else { return }
            self.undo.validate(contextBeforeInput: self.contextBeforeInput?())
            if self.canUndo != self.undo.canUndo {
                self.canUndo = self.undo.canUndo
            }
            if !self.canUndo, self.offersUndoFirst {
                self.offersUndoFirst = false
            }
        }
    }

    // MARK: - Quick Catch-Up Window

    /// Remembers the window chosen in the drawer for Yap and the Live Activity too.
    func setCatchUpWindow(_ window: YapCatchUpWindow) {
        guard hasFullAccess else { return }
        // Read again first, so nothing Yap saved in the meantime is overwritten.
        var fresh = store.loadSettings()
        guard fresh.defaultCatchUpWindow != window else { return }
        fresh.defaultCatchUpWindow = window
        store.saveSettings(fresh)
        settings = fresh
    }

    // MARK: - Helpers

    /// Without Full Access the shared container cannot be written, so nothing is logged.
    func log(_ event: String, _ fields: KeyValuePairs<String, Any?> = [:]) {
        guard hasFullAccess else { return }
        yapLog(.keyboard, event, fields)
    }

    func flash(_ message: String, duration: TimeInterval = 2.2) {
        note = message
        noteTask?.cancel()
        noteTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(Int(duration * 1000)))
            guard !Task.isCancelled, let self, self.note == message else { return }
            self.note = nil
        }
    }

    private func observe(_ name: YapDarwinNotification, _ handler: @escaping @MainActor (KeyboardExtensionViewModel) -> Void) {
        let token = YapDarwinNotifier.shared.observe(name) { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                handler(self)
            }
        }
        observerTokens.append((token, name))
    }

    private func observeBridge() {
        observe(.sessionUpdated) { $0.refreshSession() }
        observe(.bridgeChanged) { $0.refreshSession() }
        observe(.keyboardDelivery) { $0.handleDirectDelivery() }
        observe(.storeUpdated) { model in
            model.settings = model.store.loadSettings()
            model.turns = model.store.loadTurns()
        }
        // A switch was flipped in Settings → Keyboard while this keyboard is alive.
        observe(.keyboardPreferencesChanged) { $0.reloadKeyboardPreferences() }
    }
}

/// The text field the keyboard types into, as the typing engine sees it.
///
/// Every read goes to the controller's `textDocumentProxy` at that moment: the proxy
/// object is replaced when the field changes, so it is never kept. What it reports may be
/// stale, `nil` or cut short, which is why nothing is decided from it directly: the
/// coordinator's shadow buffer stands between.
final class YapDocumentProxyBridge: YapTextInputBridge {
    private weak var controller: KeyboardViewController?

    init(controller: KeyboardViewController) {
        self.controller = controller
    }

    private var proxy: UITextDocumentProxy? {
        controller?.textDocumentProxy
    }

    var documentContextBeforeInput: String? { proxy?.documentContextBeforeInput }
    var documentContextAfterInput: String? { proxy?.documentContextAfterInput }
    var selectedText: String? { proxy?.selectedText }
    var hasText: Bool { proxy?.hasText ?? false }
    var documentIdentifier: String? { proxy?.documentIdentifier.uuidString }

    func insertText(_ text: String) {
        controller?.typeFromKeys(text)
    }

    func deleteBackward() {
        controller?.deleteFromKeys()
    }

    func adjustTextPosition(byCharacterOffset offset: Int) {
        proxy?.adjustTextPosition(byCharacterOffset: offset)
    }
}

/// The Yap keyboard extension. Stays light: it links only `YapCore`, never `FluidAudio`
/// or Core ML, and leaves all audio work to the host app.
final class KeyboardViewController: UIInputViewController {
    private let viewModel = KeyboardExtensionViewModel()
    private var surface: YapKeyboardSurfaceController?
    private var typing: YapKeyboardTypingSession?
    private var heightConstraint: NSLayoutConstraint?
    private var isQwerty = false
    private var drawerOpen = false
    private var autoListenWork: DispatchWorkItem?
    /// Goes up each time the contact names and text replacements are asked for, so an
    /// answer that arrives after a newer request is dropped.
    private var lexiconRequest = 0
    /// How often `textDidChange` may read the keyboard preferences again.
    private static let preferencesReloadInterval: TimeInterval = 1

    /// The keyboard's one root: both `view` and `inputView`, set in `loadView()`. The
    /// system shows `inputView`, so the surface, its edges and the height constraint all
    /// go on this view and nothing in this file reaches for `view` instead.
    ///
    /// It conforms to `UIInputViewAudioFeedback`: only then does `playInputClick()` sound,
    /// and only if the user has Keyboard Clicks on.
    private let rootInputView: YapAudibleInputView = {
        let root = YapAudibleInputView(frame: .zero, inputViewStyle: .keyboard)
        // Let the height constraint size the keyboard instead of the system default, which
        // is what clipped the top and bottom rows before.
        root.allowsSelfSizing = true
        root.backgroundColor = .clear
        // A callout over the top row of keys reaches above the keyboard's own bounds.
        root.clipsToBounds = false
        return root
    }()

    override func loadView() {
        // Both, and the same view: what is laid out is then what the system shows.
        view = rootInputView
        inputView = rootInputView
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        assert(
            view === rootInputView && inputView === rootInputView,
            "The keyboard's view and inputView must be the one root input view"
        )

        viewModel.hasFullAccess = hasFullAccess
        viewModel.needsInputModeSwitchKey = needsInputModeSwitchKey
        viewModel.insertText = { [weak self] text in
            guard let self, self.viewModel.isVisible else { return false }
            self.insertTextTracked(text)
            return true
        }
        viewModel.currentAnchor = { [weak self] in
            guard let self else { return YapDocumentAnchor(documentID: nil, contextBeforeInput: nil) }
            let proxy = self.textDocumentProxy
            return YapDocumentAnchor(
                documentID: proxy.documentIdentifier,
                contextBeforeInput: proxy.documentContextBeforeInput,
                // What kind of field this is: an empty message field and an empty search
                // field differ in these when they differ in nothing else.
                traits: YapTextTraitsFingerprint(
                    keyboardType: (proxy.keyboardType ?? .default).rawValue,
                    returnKeyType: (proxy.returnKeyType ?? .default).rawValue,
                    autocapitalizationType: (proxy.autocapitalizationType ?? .sentences).rawValue
                )
            )
        }
        viewModel.contextBeforeInput = { [weak self] in
            self?.textDocumentProxy.documentContextBeforeInput
        }
        viewModel.openHostApp = { [weak self] url, completion in
            guard let self else {
                completion(false)
                return
            }
            self.open(url, completion: completion)
        }
        viewModel.openSystemSettings = { [weak self] in
            guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
            self?.open(url, completion: { _ in })
        }

        let actions = YapKeyboardActions(
            onVoiceTap: { [weak self] in self?.viewModel.voiceTapped() },
            onVoiceHoldBegan: { [weak self] in self?.viewModel.voiceHoldBegan() },
            onVoiceHoldEnded: { [weak self] in self?.viewModel.voiceHoldEnded() },
            onVoiceCancel: { [weak self] in self?.viewModel.voiceCancelled() },
            onInsertText: { [weak self] text in
                self?.viewModel.userTyped()
                self?.insertTextTracked(text)
            },
            onDeleteBackward: { [weak self] in
                self?.viewModel.userTyped()
                self?.textDocumentProxy.deleteBackward()
                self?.viewModel.ownEditHappened()
                self?.typing?.noteExternalEdit()
            },
            onDeleteWord: { [weak self] in self?.deleteWordBackward() },
            onNewLine: { [weak self] in
                self?.viewModel.userTyped()
                self?.insertTextTracked("\n")
            },
            onUndo: { [weak self] in self?.performUndo() },
            onCopyLast: { [weak self] in self?.viewModel.copyLastResult() },
            onInsertLastAgain: { [weak self] in self?.viewModel.insertLastResultAgain() },
            onInsertPending: { [weak self] in self?.viewModel.insertPending() },
            onDiscardPending: { [weak self] in self?.viewModel.discardPending() },
            onCatchUpWindowChange: { [weak self] window in self?.viewModel.setCatchUpWindow(window) },
            onNextKeyboard: { [weak self] in self?.advanceToNextInputMode() },
            onLayoutChange: { [weak self] isQwerty, drawerOpen in
                self?.isQwerty = isQwerty
                self?.drawerOpen = drawerOpen
                self?.updateHeight(animated: true)
            }
        )

        // The keyboard's settings: Settings → Keyboard, read from the shared store and
        // mapped one for one (`YapKeyboardRuntimeSettings.init(preferences:)`). Without
        // Full Access the store cannot be read and these are Apple's defaults.
        let typing = YapKeyboardTypingSession(
            bridge: YapDocumentProxyBridge(controller: self),
            settings: YapKeyboardRuntimeSettings(preferences: viewModel.keyboardPreferences),
            field: currentField()
        )
        // From here on every change to them reaches the session as it is made.
        viewModel.onKeyboardPreferencesChanged = { [weak self] previous in
            guard let self else { return }
            self.typing?.apply(self.viewModel.keyboardPreferences, replacing: previous)
        }
        typing.onLocalEdit = { [weak self] in self?.viewModel.userTyped() }
        typing.onMicTap = { [weak self] in self?.viewModel.voiceTapped() }
        self.typing = typing
        isQwerty = typing.isDeckActive

        // SwiftUI bar and voice deck, the UIKit key deck, and the callout overlay on top.
        let surface = YapKeyboardSurfaceController(
            session: typing,
            chrome: AnyView(KeyboardExtensionRootView(viewModel: viewModel, typing: typing, actions: actions)),
            isOverSystemBackdrop: true
        )
        addChild(surface)
        surface.view.translatesAutoresizingMaskIntoConstraints = false
        rootInputView.addSubview(surface.view)
        NSLayoutConstraint.activate([
            surface.view.leadingAnchor.constraint(equalTo: rootInputView.leadingAnchor),
            surface.view.trailingAnchor.constraint(equalTo: rootInputView.trailingAnchor),
            surface.view.topAnchor.constraint(equalTo: rootInputView.topAnchor),
            surface.view.bottomAnchor.constraint(equalTo: rootInputView.bottomAnchor)
        ])
        surface.didMove(toParent: self)
        self.surface = surface

        // Globe: every touch on the key goes to the system, which switches keyboard on a
        // tap and shows its list of keyboards on a long press.
        surface.deck.globeControl.addTarget(
            self, action: #selector(handleInputModeList(from:with:)), for: .allTouchEvents
        )
        surface.deck.onGlobeTap = { [weak self] in self?.advanceToNextInputMode() }

        // Explicit height for the whole input view, on the root the system shows. Priority
        // 999 so it never fights the temporary constraints iOS installs while the keyboard
        // animates in.
        let height = rootInputView.heightAnchor.constraint(equalToConstant: currentHeight)
        height.priority = UILayoutPriority(999)
        height.isActive = true
        heightConstraint = height
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        viewModel.hasFullAccess = hasFullAccess
        viewModel.needsInputModeSwitchKey = needsInputModeSwitchKey
        updateHeight(animated: false)
        viewModel.keyboardWillAppear()
        typing?.begin(field: currentField())
        loadLexicons()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        viewModel.keyboardDidAppear()
        // Wait a beat before auto-listening: someone tapping Globe to get past Yap to
        // another keyboard is gone again before this fires.
        autoListenWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.viewModel.autoListenIfReady(isQwerty: self.isQwerty)
        }
        autoListenWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + YapBridgeTiming.autoListenDelay, execute: work)
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        autoListenWork?.cancel()
        autoListenWork = nil
        // No finger, callout or repeat outlives the keyboard, and nothing typed is kept.
        surface?.cancelInteraction()
        typing?.end()
        lexiconRequest += 1
        viewModel.keyboardDidDisappear()
    }

    override func viewWillLayoutSubviews() {
        super.viewWillLayoutSubviews()
        updateHeight(animated: false)
    }

    override func textDidChange(_ textInput: UITextInput?) {
        super.textDidChange(textInput)
        viewModel.needsInputModeSwitchKey = needsInputModeSwitchKey
        viewModel.documentChanged()
        // A change made in Yap while its notification could not be delivered (the keyboard
        // was suspended) is picked up here. At most once a second: this runs for every key.
        viewModel.reloadKeyboardPreferences(minimumInterval: Self.preferencesReloadInterval)
        typing?.hostDidChange(field: currentField())
    }

    override func selectionDidChange(_ textInput: UITextInput?) {
        super.selectionDidChange(textInput)
        viewModel.documentChanged()
        typing?.hostDidChange(field: currentField())
    }

    override func didReceiveMemoryWarning() {
        super.didReceiveMemoryWarning()
        // Forget what was typed, let the spell checker go and drop what can be redrawn.
        surface?.cancelInteraction()
        typing?.handleMemoryWarning()
        surface?.deck.purgeCaches()
    }

    // MARK: - Field And Lexicons

    /// What the focused field asks of the keyboard, read fresh from the proxy.
    private func currentField() -> YapKeyboardFieldContext {
        YapKeyboardFieldContext(
            inputTraits: textDocumentProxy,
            needsInputModeSwitchKey: needsInputModeSwitchKey
        )
    }

    /// Contact names and text replacements from the system, and the corrections Yap has
    /// learned. Both are held in memory by the typing engine and nowhere else: they are
    /// never written out or logged from here.
    private func loadLexicons() {
        lexiconRequest += 1
        let request = lexiconRequest
        requestSupplementaryLexicon { [weak self] lexicon in
            let entries = YapSupplementaryLexiconEntry.entries(from: lexicon)
            DispatchQueue.main.async {
                guard let self, self.lexiconRequest == request else { return }
                self.typing?.updateSupplementaryLexicon(entries)
            }
        }
        // The shared container can only be read with Full Access.
        guard hasFullAccess else { return }
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let learned = YapSharedStore.shared.loadLearnedCorrections()
            DispatchQueue.main.async {
                guard let self, self.lexiconRequest == request else { return }
                self.typing?.updateLearnedCorrections(learned)
            }
        }
    }

    // MARK: - Height

    private var isCompactHeight: Bool {
        traitCollection.verticalSizeClass == .compact
    }

    /// From the input view's own width, never the screen's: in a split or a floating
    /// keyboard they differ.
    private var currentHeight: CGFloat {
        YapKeyboardMetrics.height(
            isQwerty: isQwerty,
            drawerOpen: drawerOpen,
            compact: isCompactHeight,
            width: rootInputView.bounds.width
        )
    }

    private func updateHeight(animated: Bool) {
        let compact = isCompactHeight
        if viewModel.isCompact != compact {
            viewModel.isCompact = compact
        }
        let target = currentHeight
        guard let heightConstraint, heightConstraint.constant != target else { return }
        // A host that gives less than this gets the bar alone: the deck collapses itself
        // below 100 pt, and the constraint yields rather than fight the host's own.
        heightConstraint.constant = target
        guard animated, rootInputView.window != nil else { return }
        UIView.animate(withDuration: 0.2) {
            self.rootInputView.superview?.layoutIfNeeded()
        }
    }

    // MARK: - Text

    /// Text that did not come from a key: a dictation, a snippet, Catch-Up, the voice
    /// deck's own Space and Return.
    private func insertTextTracked(_ text: String) {
        textDocumentProxy.insertText(text)
        viewModel.recordInsertion(text)
        typing?.noteExternalEdit()
    }

    /// A key on the letter deck typed `text`, by way of the typing engine.
    fileprivate func typeFromKeys(_ text: String) {
        textDocumentProxy.insertText(text)
        viewModel.recordInsertion(text)
    }

    /// The typing engine deleted one character: Delete, or part of a correction.
    fileprivate func deleteFromKeys() {
        textDocumentProxy.deleteBackward()
        viewModel.ownEditHappened()
    }

    private func deleteWordBackward() {
        guard let before = textDocumentProxy.documentContextBeforeInput, !before.isEmpty else {
            textDocumentProxy.deleteBackward()
            return
        }
        var count = 0
        var chars = Array(before)
        while let last = chars.last, last.isWhitespace {
            chars.removeLast()
            count += 1
        }
        while let last = chars.last, !last.isWhitespace {
            chars.removeLast()
            count += 1
        }
        for _ in 0..<max(1, count) {
            textDocumentProxy.deleteBackward()
        }
        viewModel.userTyped()
        viewModel.ownEditHappened()
        typing?.noteExternalEdit()
    }

    /// Takes the keyboard's last insertion back out, and only that. The exact text is
    /// checked against what is in front of the cursor first: if the cursor moved, the text
    /// was edited or this is a different field, nothing is deleted.
    private func performUndo() {
        guard let count = viewModel.popUndo() else {
            viewModel.flash("Nothing to undo here")
            return
        }
        for _ in 0..<count {
            textDocumentProxy.deleteBackward()
        }
        viewModel.ownEditHappened()
        typing?.noteExternalEdit()
    }

    // MARK: - Opening The Host App

    /// Opens a URL from inside the keyboard extension.
    ///
    /// `UIApplication.shared` is unavailable to extensions, so the application object is found
    /// by walking the responder chain. The one-argument `openURL:` that used to be called this
    /// way is a no-op since iOS 18, which is why the keyboard used to sit on "Connecting…"
    /// forever. `openURL:options:completionHandler:` is the selector that still works.
    private func open(_ url: URL, completion: @escaping (Bool) -> Void) {
        let selector = NSSelectorFromString("openURL:options:completionHandler:")
        var responder: UIResponder? = self
        while let current = responder {
            if let application = current as? UIApplication, application.responds(to: selector) {
                typealias OpenFunction = @convention(c) (
                    AnyObject, Selector, NSURL, NSDictionary, (@convention(block) (Bool) -> Void)?
                ) -> Void
                guard let implementation = application.method(for: selector) else { break }
                let function = unsafeBitCast(implementation, to: OpenFunction.self)
                let handler: @convention(block) (Bool) -> Void = { success in
                    DispatchQueue.main.async { completion(success) }
                }
                function(application, selector, url as NSURL, NSDictionary(), handler)
                return
            }
            responder = current.next
        }

        guard let extensionContext else {
            completion(false)
            return
        }
        extensionContext.open(url) { success in
            DispatchQueue.main.async { completion(success) }
        }
    }
}

private struct KeyboardExtensionRootView: View {
    @ObservedObject var viewModel: KeyboardExtensionViewModel
    let typing: YapKeyboardTypingSession
    let actions: YapKeyboardActions

    var body: some View {
        YapKeyboardView(
            phase: viewModel.phase,
            liveText: viewModel.liveText,
            audioLevel: viewModel.audioLevel,
            note: viewModel.note,
            showsResultActions: viewModel.showsResultActions && viewModel.lastResult != nil,
            hasPendingResult: viewModel.pendingText != nil,
            needsInputModeSwitchKey: viewModel.needsInputModeSwitchKey,
            canUndo: viewModel.canUndo,
            offersUndoFirst: viewModel.offersUndoFirst,
            snippets: viewModel.settings.activeSnippets,
            turns: viewModel.turns,
            privacyLockEnabled: viewModel.settings.privacyLockEnabled,
            defaultCatchUpWindow: viewModel.settings.defaultCatchUpWindow,
            paintsBackdrop: false,
            isCompact: viewModel.isCompact,
            typing: typing,
            actions: actions
        )
    }
}
