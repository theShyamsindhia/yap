import UIKit
import SwiftUI
import YapCore

@MainActor
final class KeyboardExtensionViewModel: ObservableObject {
    @Published var sessionState: YapKeyboardSessionState
    @Published var settings: YapSettings
    @Published var turns: [YapTranscriptTurn]
    @Published var hasFullAccess: Bool = false
    @Published var needsInputModeSwitchKey: Bool = true
    @Published var canUndo: Bool = false

    private let store = YapSharedStore.shared
    private var lastInsertedFinalId: UUID?
    private var undoLengths: [Int] = []
    private var sessionObserverToken: UUID?
    private var storeObserverToken: UUID?

    var onAutoInsertFinalText: ((String) -> Void)?

    init() {
        self.sessionState = store.loadKeyboardSession()
        self.settings = store.loadSettings()
        self.turns = store.loadTurns()
        self.lastInsertedFinalId = sessionState.finalTextId
        observeBridge()
    }

    deinit {
        if let token = sessionObserverToken {
            YapDarwinNotifier.shared.removeObserver(token, for: .sessionUpdated)
        }
        if let token = storeObserverToken {
            YapDarwinNotifier.shared.removeObserver(token, for: .storeUpdated)
        }
    }

    func reloadAll() {
        settings = store.loadSettings()
        turns = store.loadTurns()
        refreshSession()
    }

    func refreshSession() {
        let latest = store.loadKeyboardSession()
        sessionState = latest

        if latest.status == .completed,
           let finalId = latest.finalTextId,
           finalId != lastInsertedFinalId,
           let finalText = latest.finalText,
           !finalText.isEmpty {
            lastInsertedFinalId = finalId
            onAutoInsertFinalText?(finalText + " ")
        }
    }

    func recordInsertion(length: Int) {
        guard length > 0 else { return }
        undoLengths.append(length)
        if undoLengths.count > 20 {
            undoLengths.removeFirst()
        }
        canUndo = !undoLengths.isEmpty
    }

    func popUndoLength() -> Int {
        let count = undoLengths.popLast() ?? 0
        canUndo = !undoLengths.isEmpty
        return count
    }

    func postStartDictationCommand() {
        store.postKeyboardCommand(YapKeyboardCommand(action: .startDictation, payload: "keyboard"))
        sessionState.status = .connecting
        sessionState.partialText = "Connecting to Yap voice bridge…"
    }

    func postStopDictationCommand() {
        store.postKeyboardCommand(YapKeyboardCommand(action: .stopDictation, payload: "keyboard"))
        sessionState.status = .processing
    }

    private func observeBridge() {
        sessionObserverToken = YapDarwinNotifier.shared.observe(.sessionUpdated) { [weak self] in
            Task { @MainActor [weak self] in
                self?.refreshSession()
            }
        }
        storeObserverToken = YapDarwinNotifier.shared.observe(.storeUpdated) { [weak self] in
            Task { @MainActor [weak self] in
                self?.reloadAll()
            }
        }
    }
}

/// Real iOS Custom Keyboard App Extension (`UIInputViewController`) hosting `YapKeyboardView`.
/// Strictly lightweight (<25 MB RAM): links only `YapCore`, never `FluidAudio` or Core ML models.
final class KeyboardViewController: UIInputViewController {
    private let viewModel = KeyboardExtensionViewModel()
    private var hostingController: UIHostingController<KeyboardExtensionRootView>?

    override func viewDidLoad() {
        super.viewDidLoad()

        viewModel.hasFullAccess = hasFullAccess
        viewModel.needsInputModeSwitchKey = needsInputModeSwitchKey
        viewModel.onAutoInsertFinalText = { [weak self] text in
            self?.insertTextTracked(text)
        }

        let rootView = KeyboardExtensionRootView(
            viewModel: viewModel,
            onDictateTap: { [weak self] in
                self?.handleDictateTap()
            },
            onInsertText: { [weak self] text in
                self?.insertTextTracked(text)
            },
            onDeleteBackward: { [weak self] in
                self?.textDocumentProxy.deleteBackward()
            },
            onDeleteWord: { [weak self] in
                self?.deleteWordBackward()
            },
            onNewLine: { [weak self] in
                self?.insertTextTracked("\n")
            },
            onUndo: { [weak self] in
                self?.performUndo()
            },
            onNextKeyboard: { [weak self] in
                self?.advanceToNextInputMode()
            },
            onOpenSettings: { [weak self] in
                self?.openURL(URL(string: UIApplication.openSettingsURLString))
            }
        )

        let hosting = UIHostingController(rootView: rootView)
        hosting.view.backgroundColor = .clear
        hosting.view.translatesAutoresizingMaskIntoConstraints = false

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
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        viewModel.hasFullAccess = hasFullAccess
        viewModel.needsInputModeSwitchKey = needsInputModeSwitchKey
        viewModel.reloadAll()
    }

    override func textDidChange(_ textInput: UITextInput?) {
        super.textDidChange(textInput)
        viewModel.needsInputModeSwitchKey = needsInputModeSwitchKey
    }

    // MARK: - Actions

    private func handleDictateTap() {
        guard hasFullAccess else {
            openURL(URL(string: UIApplication.openSettingsURLString))
            return
        }

        if viewModel.sessionState.status == .listening || viewModel.sessionState.status == .connecting {
            viewModel.postStopDictationCommand()
        } else {
            viewModel.postStartDictationCommand()
            // Also wake host app via yap://dictate if background audio session isn't already warm.
            if let url = URL(string: "yap://dictate") {
                openURL(url)
            }
        }
    }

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

    private func openURL(_ url: URL?) {
        guard let url else { return }
        let selector = sel_registerName("openURL:")
        var responder: UIResponder? = self
        while let current = responder {
            if current.responds(to: selector) {
                current.perform(selector, with: url)
                return
            }
            responder = current.next
        }
        extensionContext?.open(url, completionHandler: nil)
    }
}

private struct KeyboardExtensionRootView: View {
    @ObservedObject var viewModel: KeyboardExtensionViewModel
    let onDictateTap: () -> Void
    let onInsertText: (String) -> Void
    let onDeleteBackward: () -> Void
    let onDeleteWord: () -> Void
    let onNewLine: () -> Void
    let onUndo: () -> Void
    let onNextKeyboard: () -> Void
    let onOpenSettings: () -> Void

    var body: some View {
        YapKeyboardView(
            sessionState: viewModel.sessionState,
            hasFullAccess: viewModel.hasFullAccess,
            needsInputModeSwitchKey: viewModel.needsInputModeSwitchKey,
            canUndo: viewModel.canUndo,
            snippets: viewModel.settings.snippets,
            turns: viewModel.turns,
            privacyLockEnabled: viewModel.settings.privacyLockEnabled,
            defaultCatchUpWindow: viewModel.settings.defaultCatchUpWindow,
            onDictateTap: onDictateTap,
            onInsertText: onInsertText,
            onDeleteBackward: onDeleteBackward,
            onDeleteWord: onDeleteWord,
            onNewLine: onNewLine,
            onUndo: onUndo,
            onNextKeyboard: onNextKeyboard,
            onOpenSettings: onOpenSettings
        )
    }
}
