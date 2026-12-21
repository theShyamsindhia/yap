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

    /// What a field of this kind asks of the keyboard. An address, an email and a search
    /// start in lowercase, as they do in Safari and Mail; the others say nothing and get
    /// sentences.
    var autocapitalizationKind: YapAutocapitalizationKind? {
        switch self {
        case .url, .email, .search: return YapAutocapitalizationKind.none
        case .standard, .numbers, .decimal: return nil
        }
    }

    /// A search field keeps Search off until there is something to search for.
    var enablesReturnKeyAutomatically: Bool {
        self == .search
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
    /// Settings → Keyboard as the session last took it.
    private var appliedPreferences: YapKeyboardPreferences

    /// - Parameter preferences: Settings → Keyboard as the shared store has it, the same
    ///   place the keyboard extension reads it from.
    init(preferences: YapKeyboardPreferences = YapSharedStore.shared.loadKeyboardPreferences()) {
        appliedPreferences = preferences
        session = YapKeyboardTypingSession(
            bridge: document,
            settings: YapKeyboardRuntimeSettings(preferences: preferences),
            field: YapKeyboardFieldContext(showsGlobe: false, showsMic: true)
        )
        document.willChange = { [weak self] in self?.pushUndoSnapshot() }
        document.didChange = { [weak self] in self?.refresh() }
        session.onLocalEdit = { [weak self] in
            guard let self, self.showsResultActions else { return }
            self.showsResultActions = false
        }
        // The panel's height and backdrop follow the session, so its changes redraw the page.
        sessionChanges = session.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }
        isQwerty = session.isDeckActive
    }

    /// Takes Settings → Keyboard as it is now: every switch reaches the keys under the
    /// user's fingers the moment it is flipped, as it does in the extension.
    func apply(_ preferences: YapKeyboardPreferences) {
        guard preferences != appliedPreferences else { return }
        let previous = appliedPreferences
        appliedPreferences = preferences
        session.apply(preferences, replacing: previous)
    }

    var text: String { textBefore + textAfter }

    var wordCount: Int {
        text.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).count
    }

    /// "1 word", "2 words".
    var wordCountLabel: String {
        let count = wordCount
        return count == 1 ? "1 word" : "\(count) words"
    }

    private var fieldContext: YapKeyboardFieldContext {
        YapKeyboardFieldContext(
            keyboardType: field.keyboardType,
            appearance: appearance,
            traits: YapTextFieldTraits(
                keyboardKind: field.keyboardKind,
                autocapitalizationKind: field.autocapitalizationKind,
                enablesReturnKeyAutomatically: field.enablesReturnKeyAutomatically
            ),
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

    /// "Reset Text": the text and everything Undo remembers.
    func reset() {
        document.storage.setText("")
        undoStack = []
        canUndo = false
        showsResultActions = false
        note = nil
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

/// Settings → Keyboard → Keyboard Sandbox: the keyboard itself, to try out without leaving
/// Yap. It is the same keyboard that appears in other apps: the SwiftUI bar and voice deck,
/// the UIKit multi-touch key deck over it, and the callout overlay on top
/// (`YapKeyboardSurfaceController`), typing into a document held in memory.
///
/// The tab bar is hidden while this is on screen, so the keyboard sits at the bottom edge
/// the way it does in any app, with nothing stacked under it.
struct KeyboardSandboxView: View {
    @EnvironmentObject private var model: YapAppModel
    @Environment(\.colorScheme) private var colorScheme
    @StateObject private var sandbox = KeyboardSandboxModel()

    var body: some View {
        List {
            sandboxSection
            bridgeSection
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Keyboard Sandbox")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .tabBar)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Reset Text") {
                    sandbox.reset()
                }
                .disabled(sandbox.text.isEmpty && !sandbox.canUndo)
                .accessibilityIdentifier("keyboard_sandbox_reset")
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            keyboardPanel
        }
        .onAppear {
            // The Mic key on the letter deck: back to voice, and listen.
            sandbox.session.onMicTap = { startSandboxDictation(.tap) }
            // Whatever was changed in Settings → Keyboard on the way here.
            sandbox.apply(model.keyboardPreferences)
        }
        .onChange(of: model.keyboardPreferences) { _, preferences in
            sandbox.apply(preferences)
        }
        .onDisappear {
            // Leaving with the microphone open would leave a dictation with nowhere to go.
            if model.sandboxPhase.isListening {
                model.cancelDictation()
            }
        }
    }

    // MARK: - Try It

    private var sandboxSection: some View {
        Section {
            ScrollView {
                // Read-only on purpose: the system keyboard would cover the one being tried out.
                Group {
                    if sandbox.text.isEmpty {
                        Text("Type on the keys, hold the mic and talk, or tap it for hands-free.")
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
            .frame(minHeight: 96, maxHeight: 168)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Sandbox text")
            .accessibilityValue(sandbox.text)
            .accessibilityIdentifier("keyboard_sandbox_editor")

            if !sandbox.text.isEmpty {
                HStack {
                    Text(sandbox.wordCountLabel)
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
                    .accessibilityIdentifier("keyboard_sandbox_copy")
                    Button("Clear") {
                        sandbox.clear()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .accessibilityIdentifier("keyboard_sandbox_clear")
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
        } footer: {
            Text("This is the same keyboard that appears in other apps. Pick a field type to see the keys an app would get for it. Nothing typed here is kept.")
        }
    }

    /// One pill per kind of field: each brings up the letter keys laid out for it.
    ///
    /// Six pills are wider than an iPhone, so the strip scrolls. It runs the full width of
    /// its row and rests 20 pt in from each side, in line with the rows round it: a pill
    /// that is scrolled away slides under the row's own edge instead of being cut off
    /// part-way across it.
    private var fieldSwitcher: some View {
        ScrollViewReader { proxy in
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
                            // The chosen pill is the label color with the background color
                            // on it, like the app's primary button: the app's tint is the
                            // label color too, so white on the tint vanishes in Dark.
                            Text(field.rawValue)
                                .font(.subheadline.weight(isOn ? .semibold : .regular))
                                .foregroundStyle(isOn ? Color(uiColor: .systemBackground) : Color.primary)
                                .lineLimit(1)
                                .fixedSize()
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(
                                    isOn ? Color(uiColor: .label) : Color(uiColor: .tertiarySystemFill),
                                    in: Capsule()
                                )
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .id(field)
                        .accessibilityAddTraits(isOn ? .isSelected : [])
                        .accessibilityIdentifier("keyboard_sandbox_field_\(field.rawValue.lowercased())")
                    }
                }
            }
            .contentMargins(.horizontal, 20, for: .scrollContent)
            .onChange(of: sandbox.field) { _, field in
                // A pill chosen at the edge comes fully into view.
                withAnimation(.snappy(duration: 0.25)) {
                    proxy.scrollTo(field, anchor: .center)
                }
            }
        }
        .listRowInsets(EdgeInsets(top: 6, leading: 0, bottom: 6, trailing: 0))
    }

    /// Whether dictating from the keyboard in another app would work right now.
    private var bridgeSection: some View {
        Section {
            LabeledContent {
                HStack(spacing: 5) {
                    Circle()
                        .fill(model.isVoiceBridgeWarm ? YapTheme.success : Color(uiColor: .systemGray3))
                        .frame(width: 7, height: 7)
                        .accessibilityHidden(true)
                    // Re-read every 20 s so the end of the window shows up unprompted.
                    TimelineView(.periodic(from: .now, by: 20)) { _ in
                        Text(bridgeStatus)
                            .monospacedDigit()
                    }
                }
            } label: {
                YapRowLabel("Voice Bridge", systemImage: "dot.radiowaves.left.and.right")
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("keyboard_sandbox_bridge_status")
        }
    }

    private var bridgeStatus: String {
        guard let until = model.bridgeWarmUntil else { return "Off" }
        if model.isVoiceBridgeStarting { return "Turning on…" }
        guard model.isVoiceBridgeWarm else { return "Paused" }
        return "On until \(until.formatted(date: .omitted, time: .shortened))"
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
        // 2 pt over the bar: with its 42 pt and the 6 pt under it, the top row of keys
        // starts 50 pt down, as it does under the system's QuickType bar on iOS 27.
        .padding(.top, 2)
        .padding(.bottom, 4)
        // The keyboard's own backdrop, edge to edge and down under the home indicator, the
        // way a keyboard sits in any app. The tab bar is hidden on this page.
        .background(palette.backdrop.ignoresSafeArea(edges: .bottom))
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
}
