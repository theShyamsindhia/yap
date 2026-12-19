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
    @Published var lastResult: String?
    @Published var settings: YapSettings
    @Published var turns: [YapTranscriptTurn]
    @Published var hasFullAccess: Bool = false
    @Published var needsInputModeSwitchKey: Bool = true
    @Published var canUndo: Bool = false
    @Published var isCompact: Bool = false

    /// Inserts text at the cursor and returns whether the keyboard is on screen to receive it.
    var insertText: ((String) -> Bool)?
    /// Opens the host app. The completion reports whether iOS accepted the request.
    var openHostApp: ((URL, @escaping (Bool) -> Void) -> Void)?
    var openSystemSettings: (() -> Void)?

    private let store: YapSharedStore
    private var activeRequest: YapKeyboardPendingRequest?
    private var lastInsertedFinalId: UUID?
    private var undoLengths: [Int] = []
    private var watchdog: Task<Void, Never>?
    private var noteTask: Task<Void, Never>?
    private var warmthTimer: Timer?
    private var observerTokens: [(UUID, YapDarwinNotification)] = []
    private(set) var isVisible = false
    private var lastDeliveryAt = Date.distantPast

    /// A request older than this is abandoned rather than resumed.
    private static let requestLifetime: TimeInterval = 10 * 60

    init(store: YapSharedStore = .shared) {
        self.store = store
        self.settings = store.loadSettings()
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
        turns = store.loadTurns()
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

    func keyboardDidDisappear() {
        isVisible = false
        warmthTimer?.invalidate()
        warmthTimer = nil
    }

    /// Called ~220 ms after the keyboard appears. Starts listening only when the bridge is
    /// already warm; a cold bridge is never woken without a tap, so nothing steals focus.
    func autoListenIfReady() {
        guard isVisible else { return }
        // Text that was just inserted on the way back from Yap should not start another take.
        guard Date().timeIntervalSince(lastDeliveryAt) > 2 else { return }
        let warm = store.isBridgeWarm()
        guard YapBridgeLogic.shouldAutoListen(
            hasFullAccess: hasFullAccess,
            autoListenEnabled: settings.autoListenOnKeyboardAppear,
            isWarm: warm,
            isBusy: phase.isBusy || activeRequest != nil
        ) else { return }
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

    private func start(trigger: YapDictationTrigger) {
        let decision = YapBridgeLogic.decideStart(
            hasFullAccess: hasFullAccess,
            status: store.loadBridgeStatus()
        )
        switch decision {
        case .needsFullAccess:
            phase = .needsFullAccess
            openSystemSettings?()

        case .startWarm:
            let request = YapKeyboardPendingRequest(trigger: trigger)
            begin(request)
            store.postKeyboardCommand(YapKeyboardCommand(
                action: .startDictation,
                payload: "keyboard",
                requestId: request.id,
                trigger: trigger
            ))
            armWatchdog(after: YapBridgeTiming.wakeAckTimeout) { model in
                // Yap stopped answering even though its heartbeat looked fresh.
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
        let request = YapKeyboardPendingRequest(trigger: .tap)
        begin(request)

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
        phase = .connecting
    }

    private func finish() {
        guard let request = activeRequest else {
            refreshIdlePhase()
            return
        }
        store.postKeyboardCommand(YapKeyboardCommand(
            action: .stopDictation,
            payload: "keyboard",
            requestId: request.id
        ))
        phase = .processing
        armWatchdog(after: YapBridgeTiming.finishTimeout) { model in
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
            guard isVisible else { return }
            watchdog?.cancel()
            let text = session.finalText ?? ""
            if !text.isEmpty, session.finalTextId != lastInsertedFinalId {
                lastInsertedFinalId = session.finalTextId
                deliver(text)
            }
            abandonRequest()
            refreshIdlePhase()
        case .idle:
            watchdog?.cancel()
            let quiet = request.trigger == .autoListen
            abandonRequest()
            refreshIdlePhase()
            if !quiet {
                flash(session.errorMessage ?? "Didn't catch that")
            }
        case .error:
            watchdog?.cancel()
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

    private func deliver(_ text: String) {
        let inserted = insertText?(text + " ") ?? false
        lastResult = text
        lastDeliveryAt = Date()
        if settings.autoCopyDictations, hasFullAccess {
            UIPasteboard.general.string = text
            flash(inserted ? "Inserted · Copied" : "Copied")
        } else if inserted {
            flash("Inserted")
        }
    }

    // MARK: - Result Actions

    func copyLastResult() {
        guard let lastResult else { return }
        guard hasFullAccess else {
            flash("Copy needs Full Access")
            return
        }
        UIPasteboard.general.string = lastResult
        flash("Copied")
    }

    func pasteLastResult() {
        guard let lastResult else { return }
        if insertText?(lastResult + " ") ?? false {
            flash("Inserted")
        }
    }

    // MARK: - Undo

    func recordInsertion(length: Int) {
        guard length > 0 else { return }
        undoLengths.append(length)
        if undoLengths.count > 20 {
            undoLengths.removeFirst()
        }
        canUndo = true
    }

    func popUndoLength() -> Int {
        let count = undoLengths.popLast() ?? 0
        canUndo = !undoLengths.isEmpty
        return count
    }

    // MARK: - Helpers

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
        observe(.storeUpdated) { model in
            model.settings = model.store.loadSettings()
            model.turns = model.store.loadTurns()
        }
    }
}

/// The Yap keyboard extension. Stays light: it links only `YapCore`, never `FluidAudio`
/// or Core ML, and leaves all audio work to the host app.
final class KeyboardViewController: UIInputViewController {
    private let viewModel = KeyboardExtensionViewModel()
    private var hostingController: UIHostingController<KeyboardExtensionRootView>?
    private var heightConstraint: NSLayoutConstraint?
    private var isQwerty = false
    private var drawerOpen = false
    private var autoListenWork: DispatchWorkItem?

    override func viewDidLoad() {
        super.viewDidLoad()

        // Let the height constraint below size the keyboard instead of the system default,
        // which is what clipped the top and bottom rows before.
        inputView?.allowsSelfSizing = true
        view.backgroundColor = .clear

        viewModel.hasFullAccess = hasFullAccess
        viewModel.needsInputModeSwitchKey = needsInputModeSwitchKey
        viewModel.insertText = { [weak self] text in
            guard let self, self.viewModel.isVisible else { return false }
            self.insertTextTracked(text)
            return true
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
            onInsertText: { [weak self] text in self?.insertTextTracked(text) },
            onDeleteBackward: { [weak self] in self?.textDocumentProxy.deleteBackward() },
            onDeleteWord: { [weak self] in self?.deleteWordBackward() },
            onNewLine: { [weak self] in self?.insertTextTracked("\n") },
            onUndo: { [weak self] in self?.performUndo() },
            onCopyLast: { [weak self] in self?.viewModel.copyLastResult() },
            onPasteLast: { [weak self] in self?.viewModel.pasteLastResult() },
            onNextKeyboard: { [weak self] in self?.advanceToNextInputMode() },
            onLayoutChange: { [weak self] isQwerty, drawerOpen in
                self?.isQwerty = isQwerty
                self?.drawerOpen = drawerOpen
                self?.updateHeight(animated: true)
            }
        )

        let hosting = UIHostingController(
            rootView: KeyboardExtensionRootView(viewModel: viewModel, actions: actions)
        )
        hosting.view.backgroundColor = .clear
        hosting.view.translatesAutoresizingMaskIntoConstraints = false
        // The SwiftUI deck is laid out for the exact height requested below, so it must not
        // also be inset by safe areas or pushed around by keyboard avoidance.
        hosting.safeAreaRegions = []
        hosting.sizingOptions = []

        addChild(hosting)
        view.addSubview(hosting.view)
        NSLayoutConstraint.activate([
            hosting.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            hosting.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            hosting.view.topAnchor.constraint(equalTo: view.topAnchor),
            hosting.view.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
        hosting.didMove(toParent: self)
        hostingController = hosting

        // Explicit height for the whole input view. Priority 999 so it never fights the
        // temporary constraints iOS installs while the keyboard animates in.
        let height = view.heightAnchor.constraint(equalToConstant: currentHeight)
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
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        // Wait a beat before auto-listening: someone tapping Globe to get past Yap to
        // another keyboard is gone again before this fires.
        autoListenWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.viewModel.autoListenIfReady()
        }
        autoListenWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + YapBridgeTiming.autoListenDelay, execute: work)
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        autoListenWork?.cancel()
        autoListenWork = nil
        viewModel.keyboardDidDisappear()
    }

    override func viewWillLayoutSubviews() {
        super.viewWillLayoutSubviews()
        updateHeight(animated: false)
    }

    override func textDidChange(_ textInput: UITextInput?) {
        super.textDidChange(textInput)
        viewModel.needsInputModeSwitchKey = needsInputModeSwitchKey
    }

    // MARK: - Height

    private var isCompactHeight: Bool {
        traitCollection.verticalSizeClass == .compact
    }

    private var currentHeight: CGFloat {
        YapKeyboardMetrics.height(isQwerty: isQwerty, drawerOpen: drawerOpen, compact: isCompactHeight)
    }

    private func updateHeight(animated: Bool) {
        let compact = isCompactHeight
        if viewModel.isCompact != compact {
            viewModel.isCompact = compact
        }
        let target = currentHeight
        guard let heightConstraint, heightConstraint.constant != target else { return }
        heightConstraint.constant = target
        guard animated, view.window != nil else { return }
        UIView.animate(withDuration: 0.2) {
            self.view.superview?.layoutIfNeeded()
        }
    }

    // MARK: - Text

    private func insertTextTracked(_ text: String) {
        textDocumentProxy.insertText(text)
        viewModel.recordInsertion(length: text.count)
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
    }

    private func performUndo() {
        let count = viewModel.popUndoLength()
        guard count > 0 else { return }
        for _ in 0..<count {
            textDocumentProxy.deleteBackward()
        }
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
    let actions: YapKeyboardActions

    var body: some View {
        YapKeyboardView(
            phase: viewModel.phase,
            liveText: viewModel.liveText,
            audioLevel: viewModel.audioLevel,
            note: viewModel.note,
            lastResult: viewModel.lastResult,
            needsInputModeSwitchKey: viewModel.needsInputModeSwitchKey,
            canUndo: viewModel.canUndo,
            snippets: viewModel.settings.activeSnippets,
            turns: viewModel.turns,
            privacyLockEnabled: viewModel.settings.privacyLockEnabled,
            defaultCatchUpWindow: viewModel.settings.defaultCatchUpWindow,
            paintsBackdrop: false,
            isCompact: viewModel.isCompact,
            actions: actions
        )
    }
}
