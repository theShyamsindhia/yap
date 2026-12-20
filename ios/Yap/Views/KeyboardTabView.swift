import Combine
import SwiftUI
import UIKit
import YapCore

/// The kinds of field the sandbox can pretend to be, one per keyboard layout.
enum KeyboardSandboxField: String, CaseIterable, Identifiable {
    case standard = "Default"
    case url = "URL"
    case email = "Email"
    case search = "Search"
    case numbers = "Numbers"
    case decimal = "Decimal"

    var id: String { rawValue }

    var keyboardType: YapKeyboardType {
        switch self {
        case .standard: return .default
        case .url: return .URL
        case .email: return .emailAddress
        case .search: return .webSearch
        case .numbers: return .numberPad
        case .decimal: return .decimalPad
        }
    }

    var keyboardKind: YapKeyboardKind {
        switch self {
        case .standard: return .default
        case .url: return .url
        case .email: return .emailAddress
        case .search: return .webSearch
        case .numbers: return .numberPad
        case .decimal: return .decimalPad
        }
    }
}

/// The sandbox's text field: a document held in memory, with a cursor. The keyboard types
/// into it through the same bridge protocol it uses for a real app's field.
final class KeyboardSandboxDocument: YapTextInputBridge {
    let storage = YapInMemoryTextBridge(documentIdentifier: KeyboardSandboxField.standard.rawValue)
    /// Called before and after the keyboard changes the text or moves the cursor.
    var willChange: (() -> Void)?
    var didChange: (() -> Void)?

    var documentContextBeforeInput: String? { storage.documentContextBeforeInput }
    var documentContextAfterInput: String? { storage.documentContextAfterInput }
    var selectedText: String? { storage.selectedText }
    var hasText: Bool { storage.hasText }
    var documentIdentifier: String? { storage.documentIdentifier }

    func insertText(_ text: String) {
        willChange?()
        storage.insertText(text)
        didChange?()
    }

    func deleteBackward() {
        willChange?()
        storage.deleteBackward()
        didChange?()
    }

    func adjustTextPosition(byCharacterOffset offset: Int) {
        storage.adjustTextPosition(byCharacterOffset: offset)
        didChange?()
    }
}

/// Everything the keyboard sandbox keeps: its document, the typing session the real
/// keyboard uses, and which field and appearance it is trying out.
@MainActor
final class KeyboardSandboxModel: ObservableObject {
    @Published private(set) var textBefore = ""
    @Published private(set) var textAfter = ""
    @Published private(set) var canUndo = false
    @Published var note: String?
    /// The bar offers Copy and Insert Again for the dictation that was just inserted.
    @Published var showsResultActions = false
    @Published var isQwerty = false
    @Published var drawerOpen = false
    @Published var field = KeyboardSandboxField.standard {
        didSet {
            guard field != oldValue else { return }
            // A different field is a different document: the keyboard starts clean in it.
            document.storage.documentIdentifier = field.rawValue
            session.begin(field: fieldContext)
            session.isDeckActive = true
        }
    }
    @Published var appearance = YapKeyboardAppearanceMode.default {
        didSet {
            guard appearance != oldValue else { return }
            session.hostDidChange(field: fieldContext)
        }
    }

    let document = KeyboardSandboxDocument()
    let session: YapKeyboardTypingSession

    private var undoStack: [(text: String, cursor: Int)] = []
    private var snapshotTakenThisTurn = false
    private var sessionChanges: AnyCancellable?

    init() {
        session = YapKeyboardTypingSession(
            bridge: document,
            settings: YapKeyboardRuntimeSettings(),
            field: YapKeyboardFieldContext(showsGlobe: false, showsMic: true)
        )
        document.willChange = { [weak self] in self?.pushUndoSnapshot() }
        document.didChange = { [weak self] in self?.refresh() }
        session.onLocalEdit = { [weak self] in
            guard let self, self.showsResultActions else { return }
            self.showsResultActions = false
        }
        // The panel's height and backdrop follow the session, so its changes redraw the tab.
        sessionChanges = session.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }
        isQwerty = session.isDeckActive
    }

    var text: String { textBefore + textAfter }

    var wordCount: Int {
        text.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).count
    }

    private var fieldContext: YapKeyboardFieldContext {
        YapKeyboardFieldContext(
            keyboardType: field.keyboardType,
            appearance: appearance,
            traits: YapTextFieldTraits(keyboardKind: field.keyboardKind),
            showsGlobe: false,
            showsMic: true
        )
    }

    /// Dark or light as the pretend field asks, or as the app is when it says nothing.
    func scheme(fallback: ColorScheme) -> ColorScheme {
        appearance.isDark(fallbackIsDark: fallback == .dark) ? .dark : .light
    }

    /// The keyboard's height, from its own width.
    var keyboardHeight: CGFloat {
        YapKeyboardMetrics.height(isQwerty: isQwerty, drawerOpen: drawerOpen, width: session.surfaceWidth)
    }

    // MARK: Edits that do not come from the letter keys

    /// A dictation, a snippet, Catch-Up, or the voice deck's own Space and Return.
    func insert(_ text: String) {
        pushUndoSnapshot()
        document.storage.insertText(text)
        externalEditHappened()
    }

    func deleteBackward() {
        guard document.storage.hasText else { return }
        pushUndoSnapshot()
        document.storage.deleteBackward()
        externalEditHappened()
    }

    func deleteWord() {
        let count = YapBackspaceEngine.wordDeletionLength(in: document.storage.textBeforeCursor)
        guard count > 0 else { return }
        pushUndoSnapshot()
        for _ in 0..<count {
            document.storage.deleteBackward()
        }
        externalEditHappened()
    }

    func clear() {
        pushUndoSnapshot()
        document.storage.setText("")
        showsResultActions = false
        externalEditHappened()
    }

    func undo() {
        guard let previous = undoStack.popLast() else { return }
        document.storage.setText(previous.text, cursorGraphemeOffset: previous.cursor)
        canUndo = !undoStack.isEmpty
        externalEditHappened()
    }

    func flash(_ message: String) {
        note = message
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(1.4))
            if self?.note == message {
                self?.note = nil
            }
        }
    }

    private func externalEditHappened() {
        refresh()
        session.noteExternalEdit()
    }

    private func refresh() {
        let before = document.storage.textBeforeCursor
        let after = document.storage.selection + document.storage.textAfterCursor
        if textBefore != before { textBefore = before }
        if textAfter != after { textAfter = after }
    }

    /// One snapshot per turn of the run loop: a correction is several deletes and an
    /// insert, and Undo should take it back as one step.
    private func pushUndoSnapshot() {
        guard !snapshotTakenThisTurn else { return }
        snapshotTakenThisTurn = true
        DispatchQueue.main.async { [weak self] in
            self?.snapshotTakenThisTurn = false
        }
        undoStack.append((document.storage.text, document.storage.cursorGraphemeOffset))
        if undoStack.count > 25 {
            undoStack.removeFirst()
        }
        if !canUndo { canUndo = true }
    }
}

struct KeyboardTabView: View {
    @EnvironmentObject private var model: YapAppModel
    @Environment(\.colorScheme) private var colorScheme
    @StateObject private var sandbox = KeyboardSandboxModel()

    var body: some View {
        NavigationStack {
            List {
                // What still has to be done comes first, above the keyboard that is pinned
                // to the bottom. Once it is done it shrinks to one "Ready" row further down.
                if !model.keyboardSetup.isReady {
                    setupSection
                }
                sandboxSection
                keyboardSection
            }
            .listStyle(.insetGrouped)
            .navigationTitle("Keyboard")
            .navigationBarTitleDisplayMode(.large)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                keyboardPanel
            }
            .onAppear {
                // The Mic key on the letter deck: back to voice, and listen.
                sandbox.session.onMicTap = { startSandboxDictation(.tap) }
            }
        }
    }

    // MARK: - Set Up

    private var setupSection: some View {
        Section {
            Text(setupInstruction)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("keyboard_setup_instruction")

            Button {
                openSystemSettings()
            } label: {
                Label("Open Settings", systemImage: "arrow.up.forward.app")
            }
            .accessibilityIdentifier("keyboard_open_settings_button")
        } header: {
            Text("Set Up")
        } footer: {
            Text("Full Access lets the keyboard reach Yap for on-device dictation. Nothing you type leaves your iPhone.")
        }
    }

    /// Matches where "Open Settings" lands: Yap's own page in Settings, which has a
    /// Keyboards row.
    private var setupInstruction: String {
        switch model.keyboardSetup {
        case .notAdded, .ready:
            return "Open Settings → Keyboards → turn on Yap Keyboard and Allow Full Access."
        case .needsFullAccess:
            return "Open Settings → Keyboards → turn on Allow Full Access, then switch to Yap Keyboard with the Globe key."
        }
    }

    // MARK: - Try It

    private var sandboxSection: some View {
        Section {
            ScrollView {
                // Read-only on purpose: the system keyboard would cover the one being tried out.
                Group {
                    if sandbox.text.isEmpty {
                        Text("Hold the mic and talk, or tap ABC and type.")
                            .foregroundStyle(.tertiary)
                    } else {
                        // The cursor is drawn in, so the space bar's trackpad can be seen
                        // moving it.
                        Text(sandbox.textBefore).foregroundStyle(.primary)
                            + Text("|").foregroundStyle(.tint)
                            + Text(sandbox.textAfter).foregroundStyle(.primary)
                    }
                }
                .font(.body)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(minHeight: 72, maxHeight: 120)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Sandbox text")
            .accessibilityValue(sandbox.text)
            .accessibilityIdentifier("keyboard_sandbox_editor")

            if !sandbox.text.isEmpty {
                HStack {
                    Text("\(sandbox.wordCount) words")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                    Spacer()
                    Button("Copy") {
                        model.copyToClipboard(sandbox.text)
                        sandbox.flash("Copied")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    Button("Clear") {
                        sandbox.clear()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                .font(.subheadline)
            }

            fieldSwitcher

            Picker("Keyboard Appearance", selection: $sandbox.appearance) {
                Text("Auto").tag(YapKeyboardAppearanceMode.default)
                Text("Light").tag(YapKeyboardAppearanceMode.light)
                Text("Dark").tag(YapKeyboardAppearanceMode.dark)
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("keyboard_sandbox_appearance")
        } header: {
            Text("Try It")
        } footer: {
            Text("This is the same keyboard that appears in other apps. Pick a field type to see the keys an app would get for it.")
        }
    }

    /// One pill per kind of field: each brings up the letter keys laid out for it.
    private var fieldSwitcher: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(KeyboardSandboxField.allCases) { field in
                    let isOn = sandbox.field == field
                    Button {
                        if isOn {
                            sandbox.session.isDeckActive = true
                        } else {
                            sandbox.field = field
                        }
                    } label: {
                        Text(field.rawValue)
                            .font(.subheadline.weight(isOn ? .semibold : .regular))
                            .foregroundStyle(isOn ? Color.white : Color.primary)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(isOn ? Color.accentColor : Color(uiColor: .tertiarySystemFill), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(isOn ? .isSelected : [])
                    .accessibilityIdentifier("keyboard_sandbox_field_\(field.rawValue.lowercased())")
                }
            }
        }
        .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 0))
    }

    // MARK: - Yap Keyboard Controls

    private var keyboardSection: some View {
        Section {
            if model.keyboardSetup.isReady {
                LabeledContent("Yap Keyboard") {
                    HStack(spacing: 5) {
                        Text("Ready")
                        Image(systemName: "checkmark")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(YapTheme.success)
                            .accessibilityHidden(true)
                    }
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("keyboard_setup_ready")
            }

            VoiceBridgeToggleRow()

            Picker("Stay Ready For", selection: Binding(
                get: { model.settings.bridgeKeepWarmMinutes },
                set: { model.setKeepWarmMinutes($0) }
            )) {
                ForEach(YapSettings.keepWarmChoices, id: \.self) { minutes in
                    Text(YapSettings.keepWarmLabel(minutes)).tag(minutes)
                }
            }
            .accessibilityIdentifier("settings_keep_warm")

            Toggle("Listen When Keyboard Appears", isOn: Binding(
                get: { model.settings.autoListenOnKeyboardAppear },
                set: { model.settings.autoListenOnKeyboardAppear = $0; model.saveSettings() }
            ))
            .accessibilityIdentifier("settings_auto_listen")
        } header: {
            Text("Yap Keyboard")
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                if let message = model.voiceBridgeMessage {
                    Text(message)
                        .foregroundStyle(YapTheme.danger)
                        .accessibilityIdentifier("voice_bridge_message")
                }
                Text("Dictate in any app without opening Yap. The microphone stays on; audio is discarded unless you're dictating. Five minutes is enough for most: every dictation starts the time over.")
            }
        }
    }

    // MARK: - Live Keyboard

    /// The whole keyboard, stacked as it is in the extension: SwiftUI bar and voice deck,
    /// the UIKit key deck over it, and the callout overlay on top.
    private var keyboardPanel: some View {
        let palette = YapKeyboardPalette.resolve(sandbox.scheme(fallback: colorScheme))
        return YapKeyboardSurfaceRepresentable(session: sandbox.session) {
            keyboardChrome
        }
        .frame(height: sandbox.keyboardHeight)
        .padding(.horizontal, 3)
        .padding(.bottom, 9)
        // A keyboard-colored panel that ends above the tab bar. It does not run on behind
        // the floating tab bar, where it used to show as a gray shelf.
        .background(palette.backdrop, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
        .padding(.horizontal, 6)
        .padding(.top, 6)
        .padding(.bottom, 8)
        // Behind the panel and the tab bar is plain page, so the list ends at the panel
        // instead of showing through in the gap under it.
        .background(YapTheme.background.ignoresSafeArea(edges: .bottom))
    }

    private var keyboardChrome: some View {
        YapKeyboardView(
            phase: model.sandboxPhase,
            liveText: model.livePartialText,
            audioLevel: model.audioLevel,
            note: sandbox.note,
            showsResultActions: sandbox.showsResultActions && model.sandboxLastResult != nil,
            needsInputModeSwitchKey: false,
            canUndo: sandbox.canUndo,
            snippets: model.settings.activeSnippets,
            turns: model.turns,
            privacyLockEnabled: model.settings.privacyLockEnabled,
            defaultCatchUpWindow: model.settings.defaultCatchUpWindow,
            paintsBackdrop: false,
            typing: sandbox.session,
            actions: YapKeyboardActions(
                onVoiceTap: {
                    if model.sandboxPhase.isListening {
                        model.stopDictation()
                    } else {
                        startSandboxDictation(.tap)
                    }
                },
                onVoiceHoldBegan: {
                    if model.sandboxPhase.isListening {
                        model.stopDictation()
                    } else {
                        startSandboxDictation(.hold)
                    }
                },
                onVoiceHoldEnded: {
                    if model.sandboxPhase == .listening(hold: true) {
                        model.stopDictation()
                    }
                },
                onVoiceCancel: {
                    if model.sandboxPhase.isListening {
                        model.cancelDictation()
                    }
                },
                onInsertText: {
                    sandbox.showsResultActions = false
                    sandbox.insert($0)
                },
                onDeleteBackward: {
                    sandbox.showsResultActions = false
                    sandbox.deleteBackward()
                },
                onDeleteWord: {
                    sandbox.showsResultActions = false
                    sandbox.deleteWord()
                },
                onNewLine: {
                    sandbox.showsResultActions = false
                    sandbox.insert("\n")
                },
                onUndo: { sandbox.undo() },
                onCopyLast: {
                    if let last = model.sandboxLastResult {
                        model.copyToClipboard(last)
                        sandbox.flash("Copied")
                    }
                },
                onInsertLastAgain: {
                    if let last = model.sandboxLastResult {
                        sandbox.insert(last + " ")
                        sandbox.flash("Inserted")
                    }
                },
                onCatchUpWindowChange: { model.setCatchUpWindow($0) },
                onNextKeyboard: nil,
                onLayoutChange: { isQwerty, drawerOpen in
                    withAnimation(.snappy(duration: 0.2)) {
                        sandbox.isQwerty = isQwerty
                        sandbox.drawerOpen = drawerOpen
                    }
                }
            )
        )
    }

    private func startSandboxDictation(_ trigger: YapDictationTrigger) {
        sandbox.showsResultActions = false
        model.sandboxStart(trigger: trigger) { dictated in
            sandbox.insert(dictated + " ")
            sandbox.showsResultActions = true
            sandbox.flash(model.settings.autoCopyDictations ? "Inserted · Copied" : "Inserted")
        }
    }

    private func openSystemSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) {
            UIApplication.shared.open(url)
        }
    }
}

/// The one control for the keyboard voice bridge: a switch that says what state it is in.
/// On: "On until 3:11 AM". The microphone was taken away: "Paused". Otherwise "Off".
struct VoiceBridgeToggleRow: View {
    @EnvironmentObject private var model: YapAppModel

    var body: some View {
        Toggle(isOn: Binding(
            get: { model.bridgeWarmUntil != nil },
            set: { isOn in
                guard isOn != (model.bridgeWarmUntil != nil) else { return }
                YapHaptics.light()
                if isOn {
                    model.startVoiceBridge()
                } else {
                    model.stopVoiceBridge()
                }
            }
        )) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Voice Bridge")
                // Re-read every 20 s so "Paused" and the end of the window show up unprompted.
                TimelineView(.periodic(from: .now, by: 20)) { _ in
                    Text(status)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }
        }
        .accessibilityIdentifier("voice_bridge_toggle")
    }

    private var status: String {
        guard let until = model.bridgeWarmUntil else { return "Off" }
        if model.isVoiceBridgeStarting { return "Turning on…" }
        guard model.isVoiceBridgeWarm else { return "Paused" }
        return "On until \(until.formatted(date: .omitted, time: .shortened))"
    }
}
